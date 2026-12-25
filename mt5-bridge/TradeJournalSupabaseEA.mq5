//+------------------------------------------------------------------+
//|                                     TradeJournalSupabaseEA.mq5   |
//|        Pushes MT5 deals & trades straight to Supabase Realtime   |
//+------------------------------------------------------------------+
#property copyright "TradeJournal"
#property version   "1.20"
#property strict

//--- Inputs (configure in MT5 EA properties)
input string   InpSupabaseUrl         = "https://YOUR_PROJECT.supabase.co"; // Supabase Project URL
input string   InpSecretKey           = "";                                 // Supabase secret key (sb_secret_..., VPS ONLY!)
input string   InpUserId              = "";                                 // Supabase auth.users UUID (optional if no user_id column)
input string   InpAccountId           = "mt5-vps-01";                       // Unique Account ID in TradeJournal
input string   InpAccountName         = "MT5 VPS";                          // Display name in app
input string   InpBrokerName          = "Exness";                           // Broker name
input string   InpAccountCurrency     = "USD";                              // Account currency
input datetime InpStartDate           = D'1970.01.01 00:00';                // Start date for history sync (1970.01.01 = skip)

string g_lastOpenSignature = "";

//+------------------------------------------------------------------+
//| Lifecycle                                                        |
//+------------------------------------------------------------------+
int OnInit()
{
   if(StringLen(InpSupabaseUrl) == 0 || StringLen(InpSecretKey) == 0)
   {
      Print("[TradeJournal] ERROR: Set InpSupabaseUrl and InpSecretKey in EA inputs.");
      return(INIT_PARAMETERS_INCORRECT);
   }

   if(!UpsertAccount())
      Print("[TradeJournal] WARNING: Failed to upsert account on init. Verify WebRequest URL whitelist.");

   if(InpStartDate > D'1970.01.01 00:00')
      SyncHistoryFrom(InpStartDate);

   // Always sync every currently active position on startup (including rapid-fire or older ones)
   SyncOpenPositions(true);

   // Periodic safety check every 30s to catch any missed rapid-fire open positions
   EventSetTimer(30);

   Print("[TradeJournal] Ready. Listening for live MT5 deals & open positions...");
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   EventKillTimer();
}

void OnTimer()
{
   SyncOpenPositions(false);
}

//+------------------------------------------------------------------+
//| Fires immediately when a deal is added on MT5                    |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   // React immediately when SL/TP is modified on an open position
   if(trans.type == TRADE_TRANSACTION_POSITION)
   {
      SyncOpenPositions(true);
      return;
   }

   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0)
      return;

   if(!HistoryDealSelect(trans.deal))
   {
      datetime now = TimeCurrent();
      HistorySelect(now - 86400, now + 60);
      if(!HistoryDealSelect(trans.deal))
      {
         // Fallback: still sync active positions so rapid-fire entries are never missed
         SyncOpenPositions(true);
         return;
      }
   }

   ProcessDeal(trans.deal);
}

//+------------------------------------------------------------------+
//| Sync all currently active MT5 positions (handles rapid entries)  |
//+------------------------------------------------------------------+
void SyncOpenPositions(bool force)
{
   int total = PositionsTotal();
   string sig = StringFormat("%d|", total);
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      sig += StringFormat("%I64u:%.4f:%.5f:%.5f:%.5f|",
                          ticket,
                          PositionGetDouble(POSITION_VOLUME),
                          PositionGetDouble(POSITION_PRICE_OPEN),
                          PositionGetDouble(POSITION_SL),
                          PositionGetDouble(POSITION_TP));
   }

   if(!force && sig == g_lastOpenSignature)
      return;

   int synced = 0;
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;

      long   posType   = PositionGetInteger(POSITION_TYPE);
      string symbol    = PositionGetString(POSITION_SYMBOL);
      double volume    = PositionGetDouble(POSITION_VOLUME);
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl        = PositionGetDouble(POSITION_SL);
      double tp        = PositionGetDouble(POSITION_TP);
      double swap      = PositionGetDouble(POSITION_SWAP);
      double profit    = PositionGetDouble(POSITION_PROFIT);
      long   openSec   = PositionGetInteger(POSITION_TIME);
      long   posId     = PositionGetInteger(POSITION_IDENTIFIER);
      if(posId == 0) posId = (long)ticket;

      string direction  = (posType == POSITION_TYPE_BUY) ? "long" : "short";
      string openedIso  = FormatIsoUtc(ServerToUtc((datetime)openSec));
      string assetClass = InferAssetClass(symbol);
      string tradeKey   = StringFormat("mt5_%s_%I64d", InpAccountId, posId);

      // Include SL/TP only when non-zero
      string slField = (sl > 0) ? StringFormat(",\"stop_loss\":\"%.8f\"", sl) : "";
      string tpField = (tp > 0) ? StringFormat(",\"profit_target\":\"%.8f\"", tp) : "";

      string tradeJson = StringFormat(
         "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\",\"asset_class\":\"%s\","
         "\"direction\":\"%s\",\"status\":\"open\",\"opened_at\":\"%s\","
         "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\","
         "\"gross_pnl\":\"%.4f\",\"fees\":\"0\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
         "\"execution_count\":1,\"execution_ids_json\":\"[]\",\"exits_json\":\"[]\"%s%s}]",
         EscapeJson(tradeKey),
         UserIdField(),
         EscapeJson(InpAccountId),
         EscapeJson(symbol),
         assetClass,
         direction,
         openedIso,
         volume,
         volume,
         openPrice,
         profit,
         swap,
         profit + swap,
         slField,
         tpField
      );
      if(SupabasePost("/rest/v1/trades", tradeJson))
         synced++;
   }

   g_lastOpenSignature = sig;
   if(total > 0)
      PrintFormat("[TradeJournal] Synced %d/%d active open position(s).", synced, total);
}

//+------------------------------------------------------------------+
//| Backfill history deals starting from InpStartDate                |
//+------------------------------------------------------------------+
void SyncHistoryFrom(datetime fromTime)
{
   datetime toTime = TimeCurrent() + 60;
   if(fromTime >= toTime)
   {
      Print("[TradeJournal] InpStartDate is in the future; skipping history backfill.");
      return;
   }
   if(!HistorySelect(fromTime, toTime))
      return;

   int total = HistoryDealsTotal();
   ulong tickets[];
   ArrayResize(tickets, total);
   int count = 0;
   for(int i = 0; i < total; i++)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket > 0)
         tickets[count++] = ticket;
   }
   ArrayResize(tickets, count);

   PrintFormat("[TradeJournal] Backfilling %d history deals since %s...", count, TimeToString(fromTime, TIME_DATE|TIME_MINUTES));
   for(int i = 0; i < count; i++)
   {
      if(!HistoryDealSelect(tickets[i]))
      {
         HistorySelect(fromTime, toTime);
         if(!HistoryDealSelect(tickets[i]))
            continue;
      }
      ProcessDeal(tickets[i]);
   }
   Print("[TradeJournal] History backfill finished.");
}

string UserIdField()
{
   if(StringLen(InpUserId) == 0)
      return "";
   return StringFormat("\"user_id\":\"%s\",", EscapeJson(InpUserId));
}

//+------------------------------------------------------------------+
//| Upsert trading account row                                       |
//+------------------------------------------------------------------+
bool UpsertAccount()
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   string nowIso  = IsoUtcNow();
   string json = StringFormat(
      "[{\"id\":\"%s\",%s\"name\":\"%s\",\"broker\":\"%s\","
      "\"kind\":\"sync\",\"currency\":\"%s\",\"initial_balance\":\"%.2f\","
      "\"profit_calc_method\":\"fifo\",\"auto_sync\":true,\"last_sync_at\":\"%s\",\"created_at\":\"%s\"}]",
      EscapeJson(InpAccountId),
      UserIdField(),
      EscapeJson(InpAccountName),
      EscapeJson(InpBrokerName),
      EscapeJson(InpAccountCurrency),
      balance,
      nowIso,
      nowIso
   );
   return SupabasePost("/rest/v1/accounts", json);
}

//+------------------------------------------------------------------+
//| Push atomic execution + position trade snapshot                  |
//+------------------------------------------------------------------+
void ProcessDeal(ulong dealTicket)
{
   long dealType = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   if(dealType != DEAL_TYPE_BUY && dealType != DEAL_TYPE_SELL)
      return; // Skip balance/credit entries

   long entryType = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   if(entryType != DEAL_ENTRY_IN &&
      entryType != DEAL_ENTRY_OUT &&
      entryType != DEAL_ENTRY_INOUT &&
      entryType != DEAL_ENTRY_OUT_BY)
      return;

   string symbol      = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
   string side        = (dealType == DEAL_TYPE_BUY) ? "buy" : "sell";
   double volume      = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double price       = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double commission  = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double swap        = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
   double profit      = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   long   dealTimeSec = HistoryDealGetInteger(dealTicket, DEAL_TIME);
   long   dealTimeMs  = HistoryDealGetInteger(dealTicket, DEAL_TIME_MSC);
   long   positionId  = HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   string execTimeIso = FormatIsoUtc(ServerToUtc((datetime)dealTimeSec));
   string assetClass  = InferAssetClass(symbol);

   // Fee stored as positive cost in TradeJournal schema
   double absFee = MathAbs(commission);

   // 1. Deterministic execution ID & SHA-256 hash for idempotent upsert
   string execId = StringFormat("mt5-%I64u", dealTicket);
   string rawHash = StringFormat("%s|%I64u|%s|%s|%.6f|%.6f|%I64d",
                                 InpAccountId, dealTicket, symbol, side, volume, price, dealTimeMs);
   string contentHash = Sha256Hex(rawHash);

   string execJson = StringFormat(
      "[{\"id\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\",\"asset_class\":\"%s\","
      "\"side\":\"%s\",\"quantity\":\"%.8f\",\"price\":\"%.8f\",\"fee\":\"%.4f\","
      "\"swap\":\"%.4f\",\"executed_at\":\"%s\",\"source\":\"sync\",\"content_hash\":\"%s\",\"created_at\":\"%s\"}]",
      EscapeJson(execId),
      UserIdField(),
      EscapeJson(InpAccountId),
      EscapeJson(symbol),
      assetClass,
      side,
      volume,
      price,
      absFee,
      swap,
      execTimeIso,
      contentHash,
      execTimeIso
   );
   SupabasePost("/rest/v1/executions", execJson);

   // 2. Always rebuild full position lifecycle from MT5 history so closed trades are never stuck as "open"
   string tradeKey = StringFormat("mt5_%s_%I64d", InpAccountId, positionId);
   if(!HistorySelectByPosition(positionId))
      return;

   double entryQty = 0, exitQty = 0, entryNotional = 0, exitNotional = 0;
   double totalGross = 0, totalFee = 0, totalSwap = 0;
   double lastSl = 0, lastTp = 0;
   long   openedSec = 0, closedSec = dealTimeSec;
   long   openedMs  = 0, closedMs  = dealTimeMs;
   bool   isLong = (dealType == DEAL_TYPE_BUY);
   int    dealCount = 0;
   int    exitCount = 0;
   string execIdsList = "";
   string exitsList = "";

   int posDeals = HistoryDealsTotal();
   for(int i = 0; i < posDeals; i++)
   {
      ulong t = HistoryDealGetTicket(i);
      if(t == 0) continue;
      long dt = HistoryDealGetInteger(t, DEAL_TYPE);
      if(dt != DEAL_TYPE_BUY && dt != DEAL_TYPE_SELL) continue;
      long en = HistoryDealGetInteger(t, DEAL_ENTRY);
      double v = HistoryDealGetDouble(t, DEAL_VOLUME);
      double p = HistoryDealGetDouble(t, DEAL_PRICE);
      double c = MathAbs(HistoryDealGetDouble(t, DEAL_COMMISSION));
      double sw = HistoryDealGetDouble(t, DEAL_SWAP);
      double pr = HistoryDealGetDouble(t, DEAL_PROFIT);
      double sl = HistoryDealGetDouble(t, DEAL_SL);
      double tp = HistoryDealGetDouble(t, DEAL_TP);
      long ts = HistoryDealGetInteger(t, DEAL_TIME);
      long tms = HistoryDealGetInteger(t, DEAL_TIME_MSC);

      totalGross += pr;
      totalFee   += c;
      totalSwap  += sw;
      if(sl > 0) lastSl = sl;
      if(tp > 0) lastTp = tp;

      if(en == DEAL_ENTRY_IN)
      {
         if(openedSec == 0 || ts < openedSec) { openedSec = ts; openedMs = tms; isLong = (dt == DEAL_TYPE_BUY); }
         entryQty += v;
         entryNotional += v * p;
      }
      else if(en == DEAL_ENTRY_OUT || en == DEAL_ENTRY_INOUT || en == DEAL_ENTRY_OUT_BY)
      {
         if(ts >= closedSec) { closedSec = ts; closedMs = tms; }
         exitQty += v;
         exitNotional += v * p;
         if(exitCount > 0) exitsList += ",";
         exitsList += StringFormat("{\\\"executionId\\\":\\\"mt5-%I64u\\\",\\\"grossPnl\\\":\\\"%.4f\\\",\\\"quantity\\\":\\\"%.8f\\\"}", t, pr, v);
         exitCount++;
      }

      if(dealCount > 0) execIdsList += ",";
      execIdsList += StringFormat("\\\"mt5-%I64u\\\"", t);
      dealCount++;
   }

   if(openedSec == 0) openedSec = dealTimeSec;
   if(openedMs == 0)  openedMs  = dealTimeMs;

   double avgEntry = (entryQty > 0) ? (entryNotional / entryQty) : price;
   double avgExit  = (exitQty > 0) ? (exitNotional / exitQty) : price;
   double openQty  = MathMax(0.0, entryQty - exitQty);
   double netPnl   = totalGross - totalFee + totalSwap;
   long durationMs = (closedMs >= openedMs) ? (closedMs - openedMs) : 0;

   string status = "open";
   if(exitQty > 0 && openQty <= 0.0000001)
   {
      if(MathAbs(netPnl) <= 0.000001) status = "breakeven";
      else status = (netPnl > 0) ? "win" : "loss";
   }

   string direction = isLong ? "long" : "short";
   string openedIso = FormatIsoUtc(ServerToUtc((datetime)openedSec));
   string closedIso = (status != "open") ? FormatIsoUtc(ServerToUtc((datetime)closedSec)) : "";
   string slField   = (lastSl > 0) ? StringFormat(",\"stop_loss\":\"%.8f\"", lastSl) : "";
   string tpField   = (lastTp > 0) ? StringFormat(",\"profit_target\":\"%.8f\"", lastTp) : "";

   string tradeJson;
   if(StringLen(closedIso) > 0)
   {
      tradeJson = StringFormat(
         "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\",\"asset_class\":\"%s\","
         "\"direction\":\"%s\",\"status\":\"%s\",\"opened_at\":\"%s\",\"closed_at\":\"%s\","
         "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\",\"avg_exit\":\"%.8f\","
         "\"gross_pnl\":\"%.4f\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
         "\"duration_ms\":%I64d,\"execution_count\":%d,\"execution_ids_json\":\"[%s]\",\"exits_json\":\"[%s]\"%s%s}]",
         EscapeJson(tradeKey), UserIdField(), EscapeJson(InpAccountId), EscapeJson(symbol), assetClass,
         direction, status, openedIso, closedIso,
         entryQty, openQty, avgEntry, avgExit,
         totalGross, totalFee, totalSwap, netPnl,
         durationMs, dealCount, execIdsList, exitsList, slField, tpField
      );
   }
   else
   {
      tradeJson = StringFormat(
         "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\",\"asset_class\":\"%s\","
         "\"direction\":\"%s\",\"status\":\"open\",\"opened_at\":\"%s\","
         "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\","
         "\"gross_pnl\":\"%.4f\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
         "\"execution_count\":%d,\"execution_ids_json\":\"[%s]\",\"exits_json\":\"[%s]\"%s%s}]",
         EscapeJson(tradeKey), UserIdField(), EscapeJson(InpAccountId), EscapeJson(symbol), assetClass,
         direction, openedIso,
         entryQty, openQty, avgEntry,
         totalGross, totalFee, totalSwap, netPnl,
         dealCount, execIdsList, exitsList, slField, tpField
      );
   }
   SupabasePost("/rest/v1/trades", tradeJson);

   PrintFormat("[TradeJournal] Synced deal %I64u (%s %s %.2f @ %.5f)", dealTicket, symbol, side, volume, price);
}

//+------------------------------------------------------------------+
//| HTTP POST helper (Supabase PostgREST upsert)                     |
//+------------------------------------------------------------------+
bool SupabasePost(string path, string jsonBody)
{
   string base = InpSupabaseUrl;
   int len = StringLen(base);
   while(len > 0 && StringSubstr(base, len - 1, 1) == "/")
   {
      base = StringSubstr(base, 0, len - 1);
      len--;
   }
   string url = base + path;

   string headers = "apikey: " + InpSecretKey + "\r\n" +
                    "Content-Type: application/json\r\n" +
                    "Prefer: resolution=merge-duplicates,return=minimal\r\n";

   char postData[];
   char result[];
   string resultHeaders;
   int bytes = StringToCharArray(jsonBody, postData, 0, WHOLE_ARRAY, CP_UTF8);
   if(bytes > 0) ArrayResize(postData, bytes - 1); // Strip trailing null byte

   ResetLastError();
   int status = WebRequest("POST", url, headers, 10000, postData, result, resultHeaders);
   if(status >= 200 && status < 300)
      return true;

   string resp = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   PrintFormat("[TradeJournal] HTTP %d on %s (err %d): %s", status, path, GetLastError(), resp);
   return false;
}

//+------------------------------------------------------------------+
//| Utilities                                                        |
//+------------------------------------------------------------------+
// Converts MT5 broker server timestamp to true UTC using rounded 15-min offset
datetime ServerToUtc(datetime serverTime)
{
   long diff = (long)TimeCurrent() - (long)TimeGMT();
   long roundedOffset = (long)MathRound((double)diff / 900.0) * 900;
   return (datetime)((long)serverTime - roundedOffset);
}

string InferAssetClass(string sym)
{
   string u = sym;
   StringToUpper(u);
   if(StringFind(u, "BTC") >= 0 || StringFind(u, "ETH") >= 0 || StringFind(u, "SOL") >= 0 || StringFind(u, "XRP") >= 0)
      return "crypto";
   if(StringFind(u, "XAU") >= 0 || StringFind(u, "XAG") >= 0 || StringFind(u, "OIL") >= 0 ||
      StringFind(u, "US30") >= 0 || StringFind(u, "NAS") >= 0 || StringFind(u, "SPX") >= 0 ||
      StringFind(u, "USTEC") >= 0 || StringFind(u, "UK100") >= 0 || StringFind(u, "DE40") >= 0)
      return "cfd";
   if(StringLen(u) >= 6)
      return "forex";
   return "other";
}

string FormatIsoUtc(datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return StringFormat("%04d-%02d-%02dT%02d:%02d:%02dZ",
                       dt.year, dt.mon, dt.day, dt.hour, dt.min, dt.sec);
}

string IsoUtcNow()
{
   return FormatIsoUtc(TimeGMT());
}

string EscapeJson(string s)
{
   StringReplace(s, "\\", "\\\\");
   StringReplace(s, "\"", "\\\"");
   return s;
}

string Sha256Hex(string text)
{
   uchar src[];
   uchar key[];
   uchar dst[];
   int n = StringToCharArray(text, src, 0, WHOLE_ARRAY, CP_UTF8);
   if(n > 0) ArrayResize(src, n - 1);
   if(CryptEncode(CRYPT_HASH_SHA256, src, key, dst) <= 0)
      return text;

   string hex = "";
   for(int i = 0; i < ArraySize(dst); i++)
      hex += StringFormat("%02x", dst[i]);
   return hex;
}
//+------------------------------------------------------------------+
