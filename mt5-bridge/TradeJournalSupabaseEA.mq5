//+------------------------------------------------------------------+
//|                                     TradeJournalSupabaseEA.mq5   |
//|        Pushes MT5 deals & trades straight to Supabase Realtime   |
//+------------------------------------------------------------------+
#property copyright "TradeJournal"
#property version   "1.00"
#property strict

//--- Inputs (configure in MT5 EA properties)
input string   InpSupabaseUrl         = "https://YOUR_PROJECT.supabase.co"; // Supabase Project URL
input string   InpSecretKey           = "";                                 // Supabase secret key (sb_secret_..., VPS ONLY!)
input string   InpUserId              = "";                                 // Supabase auth.users UUID (optional if no user_id column)
input string   InpAccountId           = "mt5-vps-01";                       // Unique Account ID in TradeJournal
input string   InpAccountName         = "MT5 VPS";                          // Display name in app
input string   InpBrokerName          = "Exness";                           // Broker name
input string   InpAccountCurrency     = "USD";                              // Account currency
input int      InpHistoryDaysOnStart  = 0;                                  // Backfill last N days on init (0 = skip)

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

   if(InpHistoryDaysOnStart > 0)
      SyncRecentHistory(InpHistoryDaysOnStart);

   Print("[TradeJournal] Ready. Listening for live MT5 deals...");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Fires immediately when a deal is added on MT5                    |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0)
      return;

   if(!HistoryDealSelect(trans.deal))
   {
      datetime now = TimeCurrent();
      HistorySelect(now - 86400, now + 60);
      if(!HistoryDealSelect(trans.deal))
         return;
   }

   ProcessDeal(trans.deal);
}

//+------------------------------------------------------------------+
//| Backfill recent deals on startup                                 |
//+------------------------------------------------------------------+
void SyncRecentHistory(int days)
{
   datetime toTime   = TimeCurrent() + 60;
   datetime fromTime = toTime - (datetime)days * 86400;
   if(!HistorySelect(fromTime, toTime))
      return;

   int total = HistoryDealsTotal();
   PrintFormat("[TradeJournal] Backfilling %d history deals from last %d day(s)...", total, days);
   for(int i = 0; i < total; i++)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket > 0)
         ProcessDeal(ticket);
   }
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
   string json = StringFormat(
      "[{\"id\":\"%s\",%s\"name\":\"%s\",\"broker\":\"%s\","
      "\"kind\":\"sync\",\"currency\":\"%s\",\"initial_balance\":\"%.2f\","
      "\"profit_calc_method\":\"fifo\",\"auto_sync\":true,\"last_sync_at\":\"%s\"}]",
      EscapeJson(InpAccountId),
      UserIdField(),
      EscapeJson(InpAccountName),
      EscapeJson(InpBrokerName),
      EscapeJson(InpAccountCurrency),
      balance,
      IsoUtcNow()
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
   if(entryType != DEAL_ENTRY_IN && entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_INOUT)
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
   string execTimeIso = FormatIsoUtc((datetime)dealTimeSec);

   // Fee stored as positive cost in TradeJournal schema
   double absFee = MathAbs(commission);

   // 1. Deterministic execution ID & SHA-256 hash for idempotent upsert
   string execId = StringFormat("mt5-%I64u", dealTicket);
   string rawHash = StringFormat("%s|%I64u|%s|%s|%.6f|%.6f|%I64d",
                                 InpAccountId, dealTicket, symbol, side, volume, price, dealTimeMs);
   string contentHash = Sha256Hex(rawHash);

   string execJson = StringFormat(
      "[{\"id\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\","
      "\"side\":\"%s\",\"quantity\":\"%.8f\",\"price\":\"%.8f\",\"fee\":\"%.4f\","
      "\"swap\":\"%.4f\",\"executed_at\":\"%s\",\"source\":\"sync\",\"content_hash\":\"%s\"}]",
      EscapeJson(execId),
      UserIdField(),
      EscapeJson(InpAccountId),
      EscapeJson(symbol),
      side,
      volume,
      price,
      absFee,
      swap,
      execTimeIso,
      contentHash
   );
   SupabasePost("/rest/v1/executions", execJson);

   // 2. Push position trade snapshot so Realtime updates TradeJournal immediately
   string tradeKey = StringFormat("mt5_%s_%I64d", InpAccountId, positionId);

   if(entryType == DEAL_ENTRY_IN)
   {
      string direction = (dealType == DEAL_TYPE_BUY) ? "long" : "short";
      string execIdsJson = StringFormat("[\\\"%s\\\"]", execId);
      string tradeJson = StringFormat(
         "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\","
         "\"direction\":\"%s\",\"status\":\"open\",\"opened_at\":\"%s\","
         "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\","
         "\"gross_pnl\":\"0\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
         "\"execution_count\":1,\"execution_ids_json\":\"%s\",\"exits_json\":\"[]\"}]",
         EscapeJson(tradeKey),
         UserIdField(),
         EscapeJson(InpAccountId),
         EscapeJson(symbol),
         direction,
         execTimeIso,
         volume,
         volume,
         price,
         absFee,
         swap,
         -absFee + swap,
         execIdsJson
      );
      SupabasePost("/rest/v1/trades", tradeJson);
   }
   else
   {
      // Gather full position lifecycle from history
      if(!HistorySelectByPosition(positionId))
         return;

      double entryQty = 0, exitQty = 0, entryNotional = 0, exitNotional = 0;
      double totalGross = 0, totalFee = 0, totalSwap = 0;
      long   openedSec = 0, closedSec = dealTimeSec;
      long   openedMs  = 0, closedMs  = dealTimeMs;
      bool   isLong = true;
      int    dealCount = 0;
      string execIdsList = "";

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
         long ts = HistoryDealGetInteger(t, DEAL_TIME);
         long tms = HistoryDealGetInteger(t, DEAL_TIME_MSC);

         totalGross += pr;
         totalFee   += c;
         totalSwap  += sw;

         if(en == DEAL_ENTRY_IN)
         {
            if(openedSec == 0 || ts < openedSec) { openedSec = ts; openedMs = tms; isLong = (dt == DEAL_TYPE_BUY); }
            entryQty += v;
            entryNotional += v * p;
         }
         else if(en == DEAL_ENTRY_OUT || en == DEAL_ENTRY_INOUT)
         {
            if(ts >= closedSec) { closedSec = ts; closedMs = tms; }
            exitQty += v;
            exitNotional += v * p;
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
      if(openQty <= 0.0000001)
      {
         if(MathAbs(netPnl) <= 0.000001) status = "breakeven";
         else status = (netPnl > 0) ? "win" : "loss";
      }

      string direction = isLong ? "long" : "short";
      string openedIso = FormatIsoUtc((datetime)openedSec);
      string closedIso = (openQty <= 0.0000001) ? FormatIsoUtc((datetime)closedSec) : "";

      string tradeJson;
      if(StringLen(closedIso) > 0)
      {
         tradeJson = StringFormat(
            "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\","
            "\"direction\":\"%s\",\"status\":\"%s\",\"opened_at\":\"%s\",\"closed_at\":\"%s\","
            "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\",\"avg_exit\":\"%.8f\","
            "\"gross_pnl\":\"%.4f\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
            "\"duration_ms\":%I64d,\"execution_count\":%d,\"execution_ids_json\":\"[%s]\",\"exits_json\":\"[]\"}]",
            EscapeJson(tradeKey), UserIdField(), EscapeJson(InpAccountId), EscapeJson(symbol),
            direction, status, openedIso, closedIso,
            entryQty, openQty, avgEntry, avgExit,
            totalGross, totalFee, totalSwap, netPnl,
            durationMs, dealCount, execIdsList
         );
      }
      else
      {
         tradeJson = StringFormat(
            "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\","
            "\"direction\":\"%s\",\"status\":\"%s\",\"opened_at\":\"%s\","
            "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\",\"avg_exit\":\"%.8f\","
            "\"gross_pnl\":\"%.4f\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
            "\"duration_ms\":%I64d,\"execution_count\":%d,\"execution_ids_json\":\"[%s]\",\"exits_json\":\"[]\"}]",
            EscapeJson(tradeKey), UserIdField(), EscapeJson(InpAccountId), EscapeJson(symbol),
            direction, status, openedIso,
            entryQty, openQty, avgEntry, avgExit,
            totalGross, totalFee, totalSwap, netPnl,
            durationMs, dealCount, execIdsList
         );
      }
      SupabasePost("/rest/v1/trades", tradeJson);
   }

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
