//+------------------------------------------------------------------+
//|                                     TradeJournalSupabaseEA.mq5   |
//|        Pushes MT5 deals & trades straight to Supabase Realtime   |
//+------------------------------------------------------------------+
#property copyright "TradeJournal"
#property version   "1.23"
#property strict

//--- Inputs (configure in MT5 EA properties)
input string   InpSupabaseUrl         = "https://ojggrdfhkqxsvfahqkru.supabase.co"; // Supabase Project URL (must be https://)
input string   InpAnonKey             = "sb_publishable_CouCkwYZNpNqESE7t5Em7g_RrGeLVck";                                 // Supabase publishable/anon key (never sb_secret_)
sinput string  InpEmail               = ""; // Supabase email (leave blank for manual tokens)
sinput string  InpPassword            = ""; // Supabase password (visible in MT5 Inputs)
input string   InpUserId              = "";                                 // Supabase auth user UUID (optional with email)
input string   InpUserAccessToken     = "";                                 // Supabase user JWT access token
input string   InpUserRefreshToken    = "";                                 // Supabase user refresh token (used on HTTP 401)
input string   InpAccountId           = "mt5-vps-01";                       // Unique Account ID in TradeJournal
input string   InpAccountName         = "MT5 VPS";                          // Display name in app
input string   InpBrokerName          = "Exness";                           // Broker name
input string   InpAccountCurrency     = "USD";                              // Account currency
input datetime InpStartDate           = D'1970.01.01 00:00';                // Start date for history sync (1970.01.01 = skip)

string   g_supabaseUrl       = "";
string   g_anonKey           = "";
string   g_userId            = "";
string   g_userAccessToken   = "";
string   g_userRefreshToken  = "";
datetime g_nextRefreshAttempt = 0;
datetime g_tokenExpiresAt    = 0;

string g_lastOpenSignature = "";
ulong g_lastReconcileMs = 0;
ulong g_pendingDeals[];

void QueueDeal(ulong ticket)
{
   int n = ArraySize(g_pendingDeals);
   for(int i = 0; i < n; i++)
      if(g_pendingDeals[i] == ticket) return;
   if(ArrayResize(g_pendingDeals, n + 1, 32) > n)
      g_pendingDeals[n] = ticket;
   else
      PrintFormat("[TradeJournal] Cannot queue deal %I64u.", ticket);
}

struct PositionLifecycle
{
   double netQty;
   double openQty;
   double closedQty;
   double closedNotional;
   double totalOpenedQty;
   double totalEntryNotional;
   double avgEntry;
   double gross;
   double fee;
   double swap;
   double netPnl;
   double sl;
   double tp;
   bool   hasSl;
   bool   hasTp;
   bool   firstIsLong;
   datetime openedSec;
   long   openedMs;
   datetime closedSec;
   long   closedMs;
   int    dealCount;
   int    exitCount;
   string execIdsList;
   string exitsList;
};

//+------------------------------------------------------------------+
//| Lifecycle                                                        |
//+------------------------------------------------------------------+
int OnInit()
{
   g_supabaseUrl      = TrimString(InpSupabaseUrl);
   g_anonKey          = TrimString(InpAnonKey);
   g_userId           = TrimString(InpUserId);
   g_userAccessToken  = TrimString(InpUserAccessToken);
   g_userRefreshToken = TrimString(InpUserRefreshToken);
   g_tokenExpiresAt   = 0;

   if(StringLen(g_supabaseUrl) == 0 || !StartsWith(g_supabaseUrl, "https://"))
   {
      Print("[TradeJournal] ERROR: InpSupabaseUrl must start with https:// (http and empty URLs are rejected).");
      return(INIT_PARAMETERS_INCORRECT);
   }

   if(StringLen(g_anonKey) == 0)
   {
      Print("[TradeJournal] ERROR: Set InpAnonKey to your Supabase publishable/anon key.");
      return(INIT_PARAMETERS_INCORRECT);
   }

   if(StartsWithLower(g_anonKey, "sb_secret_") ||
      StartsWithLower(g_userAccessToken, "sb_secret_") ||
      StartsWithLower(g_userRefreshToken, "sb_secret_"))
   {
      Print("[TradeJournal] ERROR: sb_secret_ service-role keys are forbidden. Use the publishable/anon key plus per-user access/refresh tokens.");
      return(INIT_PARAMETERS_INCORRECT);
   }

   g_nextRefreshAttempt = 0;
   if(TrimString(InpEmail) != "" || InpPassword != "")
   {
      if(TrimString(InpEmail) == "" || InpPassword == "")
      {
         Print("[TradeJournal] Supply both InpEmail and InpPassword.");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(!RequestSession(true)) return INIT_FAILED;
   }
   else
   {
      if(!IsUuidLike(g_userId) || (g_userAccessToken == "" && g_userRefreshToken == ""))
      {
         Print("[TradeJournal] Enter email and password or a user UUID with a session token.");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(g_userAccessToken == "" && !RefreshAccessToken()) return INIT_FAILED;
   }

   if(!UpsertAccount())
   {
      Print("[TradeJournal] ERROR: Failed to upsert account on init. Verify WebRequest URL whitelist, user token, user_id and RLS policies.");
      return(INIT_FAILED);
   }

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
   if(IsAccessTokenExpiring()) RefreshAccessToken();
   // Rotate failed tickets so one unavailable deal cannot block later closes.
   int attempts = (int)MathMin(3, ArraySize(g_pendingDeals));
   for(int i = 0; i < attempts; i++)
   {
      ulong ticket = g_pendingDeals[0];
      ArrayRemove(g_pendingDeals, 0, 1);
      if(!HistoryDealSelect(ticket))
         QueueDeal(ticket);
      else
         ProcessDeal(ticket);
   }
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
         QueueDeal(trans.deal);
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

   bool signatureChanged = force || (sig != g_lastOpenSignature);
   if(!signatureChanged)
   {
      // Reconcile periodically even when open positions are unchanged, so a missed close cannot leave a ghost open row.
      if(GetTickCount64() - g_lastReconcileMs >= 300000)
         ReconcileStaleOpenTrades();
      return;
   }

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

      double reportGross = profit;
      double reportFee = 0;
      double reportSwap = swap;
      double reportNet = profit + swap;
      double reportQty = volume;
      double reportOpenQty = volume;
      double reportAvgEntry = openPrice;
      double reportSl = sl;
      double reportTp = tp;
      int    reportExecCount = 1;
      string reportExecIds = "[]";
      string reportExits = "[]";
      datetime reportOpened = (datetime)openSec;

      // Prefer the full position lifecycle from history so partial fills, reversals and exits are not overwritten
      PositionLifecycle lc;
      if(BuildPositionLifecycle(posId, lc))
      {
         reportGross = lc.gross;
         reportFee = lc.fee;
         reportSwap = lc.swap;
         reportNet = lc.gross - lc.fee + lc.swap;
         if(lc.totalOpenedQty > 0.0000001)
         {
            reportQty = lc.totalOpenedQty;
            reportAvgEntry = (lc.openQty > 0.0000001 && lc.avgEntry > 0.0)
                             ? lc.avgEntry
                             : lc.totalEntryNotional / lc.totalOpenedQty;
         }
         reportOpenQty = lc.openQty;
         // A position snapshot may predate the exit already present in history.
         if(reportOpenQty <= 0.0000001 && lc.closedQty > 0.0000001)
            continue;
         reportExecCount = lc.dealCount;
         reportExecIds = "[" + lc.execIdsList + "]";
         reportExits = "[" + lc.exitsList + "]";
         if(lc.openedSec > 0) reportOpened = lc.openedSec;
         if(lc.hasSl) reportSl = lc.sl;
         if(lc.hasTp) reportTp = lc.tp;
      }

      string direction  = (posType == POSITION_TYPE_BUY) ? "long" : "short";
      string openedIso  = FormatIsoUtc(ServerToUtc(reportOpened));
      string nowIso     = IsoUtcNow();
      string assetClass = InferAssetClass(symbol);
      string tradeKey   = StringFormat("mt5_%s_%I64d", InpAccountId, posId);

      // Include SL/TP only when non-zero
      string slField = (reportSl > 0) ? StringFormat(",\"stop_loss\":\"%.8f\"", reportSl) : "";
      string tpField = (reportTp > 0) ? StringFormat(",\"profit_target\":\"%.8f\"", reportTp) : "";

      string tradeJson = StringFormat(
         "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\",\"asset_class\":\"%s\","
         "\"direction\":\"%s\",\"status\":\"open\",\"opened_at\":\"%s\",\"updated_at\":\"%s\","
         "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\","
         "\"gross_pnl\":\"%.4f\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
         "\"execution_count\":%d,\"execution_ids_json\":\"%s\",\"exits_json\":\"%s\"%s%s}]",
         EscapeJson(tradeKey),
         UserIdField(),
         EscapeJson(InpAccountId),
         EscapeJson(symbol),
         assetClass,
         direction,
         openedIso,
         nowIso,
         reportQty,
         reportOpenQty,
         reportAvgEntry,
         reportGross,
         reportFee,
         reportSwap,
         reportNet,
         reportExecCount,
         reportExecIds,
         reportExits,
         slField,
         tpField
      );
      if(PositionSelectByTicket(ticket) && PositionGetDouble(POSITION_VOLUME) == volume &&
         SupabasePost("/rest/v1/trades", tradeJson))
         synced++;
   }

   bool allSynced = (synced == total);
   if(allSynced)
      g_lastOpenSignature = sig;
   if(total > 0)
      PrintFormat("[TradeJournal] Synced %d/%d active open position(s).", synced, total);
   ReconcileStaleOpenTrades();
}

//+------------------------------------------------------------------+
//| Repair remote open trade rows whose MT5 positions are gone       |
//+------------------------------------------------------------------+
void ReconcileStaleOpenTrades()
{
   g_lastReconcileMs = GetTickCount64();
   string prefix = StringFormat("mt5_%s_", InpAccountId);
   int prefixLen = StringLen(prefix);

   int pageSize = 200;
   int offset = 0;
   int pages = 0;
   // Bounded pagination so a large account cannot leave stale rows unchecked.
   while(pages < 50)
   {
      pages++;
      string path = StringFormat(
         "/rest/v1/trades?select=key,execution_ids_json&user_id=eq.%s&account_id=eq.%s&status=eq.open&order=key.asc&limit=%d&offset=%d",
         UrlEncode(g_userId), UrlEncode(InpAccountId), pageSize, offset
      );
      string response = "";
      if(!SupabaseGet(path, response))
         return;

      int cursor = 0;
      int objects = 0;
      bool pageShrank = false;
      while(true)
      {
         int objStart = StringFind(response, "{", cursor);
         if(objStart < 0) break;
         int objEnd = FindJsonObjectEnd(response, objStart);
         if(objEnd < 0) break;
         string objectJson = StringSubstr(response, objStart, objEnd - objStart + 1);
         cursor = objEnd + 1;
         objects++;

         string key = ExtractJsonString(objectJson, "key");
         if(key == "") continue;

         if(StringFind(key, prefix) == 0)
         {
            string idPart = StringSubstr(key, prefixLen);
            long posId = ParsePositiveLong(idPart);
            if(posId <= 0) continue;
            if(IsPositionOpenInTerminal(posId)) continue;

            int repair = RepairPositionFromHistory(posId);
            if(repair == 1)
            {
               pageShrank = true;
               PrintFormat("[TradeJournal] Repaired stale open trade %s from MT5 history.", key);
            }
            else if(repair == 0)
            {
               PrintFormat("[TradeJournal] No confirmed exit yet for %s. Keeping row.", key);
            }
            else
            {
               PrintFormat("[TradeJournal] Repair pending for %s. Check history and HTTP errors.", key);
            }
            continue;
         }

         // Any non-canonical reconstructed row on this MT5 account is a ghost, not authoritative.
         string execIdsJson = ExtractJsonString(objectJson, "execution_ids_json");
         bool isReconstructedGhost = StringFind(execIdsJson, "mt5-") >= 0;
         if(!isReconstructedGhost && execIdsJson == "" && StringFind(key, InpAccountId + "|") == 0)
            isReconstructedGhost = true;
         if(isReconstructedGhost)
         {
            PrintFormat("[TradeJournal] Deleting reconstructed ghost open trade %s.", key);
            if(DeleteRemoteOpenTrade(key))
               pageShrank = true;
         }
      }

      if(objects < pageSize)
         break;
      if(pageShrank)
         offset = 0;       // rows shifted after deletes; restart bounded scan
      else
         offset += objects;
   }
}

bool DeleteRemoteOpenTrade(string key)
{
   string path = StringFormat(
      "/rest/v1/trades?status=eq.open&key=eq.%s&account_id=eq.%s&user_id=eq.%s",
      UrlEncode(key), UrlEncode(InpAccountId), UrlEncode(g_userId)
   );
   if(SupabaseDelete(path))
   {
      PrintFormat("[TradeJournal] Deleted stale remote open trade %s.", key);
      return true;
   }
   PrintFormat("[TradeJournal] WARNING: Failed to delete stale remote open trade %s; will retry.", key);
   return false;
}

bool IsPositionOpenInTerminal(long posId)
{
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      long id = PositionGetInteger(POSITION_IDENTIFIER);
      if(id == 0) id = (long)ticket;
      if(id == posId) return true;
   }
   return false;
}

// Returns: 1 = repaired, 0 = history selected successfully and confirmed no exit deal,
//         -1 = history or position upload pending.
int RepairPositionFromHistory(long posId)
{
   if(!HistorySelectByPosition(posId))
   {
      if(!HistorySelect(0, TimeCurrent() + 60))
         return -1;
      if(!HistorySelectByPosition(posId))
         return -1;
   }

   int deals = HistoryDealsTotal();
   if(deals <= 0)
      return -1; // nothing selected; treat as unavailable rather than confirmed no-exit

   ulong exitTicket = 0;
   bool sawTradeDeal = false;
   for(int i = 0; i < deals; i++)
   {
      ulong t = HistoryDealGetTicket(i);
      if(t == 0) continue;
      long dt = HistoryDealGetInteger(t, DEAL_TYPE);
      if(dt != DEAL_TYPE_BUY && dt != DEAL_TYPE_SELL) continue;
      sawTradeDeal = true;
      long en = HistoryDealGetInteger(t, DEAL_ENTRY);
      if(en == DEAL_ENTRY_OUT || en == DEAL_ENTRY_INOUT || en == DEAL_ENTRY_OUT_BY)
      {
         exitTicket = t; // Last exit includes the final fill after partial closes.
      }
   }
   if(!sawTradeDeal)
      return -1;
   if(exitTicket == 0)
      return 0;

   if(!HistoryDealSelect(exitTicket))
   {
      HistorySelectByPosition(posId);
      if(!HistoryDealSelect(exitTicket))
         return -1;
   }
   return ProcessDeal(exitTicket, true) ? 1 : -1;
}

string ExtractJsonString(string json, string fieldName)
{
   string label = "\"" + fieldName + "\"";
   int labelPos = StringFind(json, label);
   if(labelPos < 0) return "";
   int colonPos = StringFind(json, ":", labelPos + StringLen(label));
   if(colonPos < 0) return "";
   int n = StringLen(json);
   int qStart = colonPos + 1;
   while(qStart < n && StringGetCharacter(json, qStart) != 34)
      qStart++;
   if(qStart >= n) return "";
   int qEnd = qStart + 1;
   while(qEnd < n)
   {
      ushort ch = StringGetCharacter(json, qEnd);
      if(ch == 34) break;
      if(ch == 92 && qEnd + 1 < n) qEnd++;
      qEnd++;
   }
   if(qEnd >= n) return "";
   return StringSubstr(json, qStart + 1, qEnd - qStart - 1);
}

long ParsePositiveLong(string s)
{
   int n = StringLen(s);
   if(n == 0) return 0;
   long value = 0;
   for(int i = 0; i < n; i++)
   {
      ushort c = StringGetCharacter(s, i);
      if(c < 48 || c > 57) return 0;
      if(value > 922337203685477580) return 0;
      value = value * 10 + (long)(c - 48);
   }
   return value;
}

//+------------------------------------------------------------------+
//| Position lifecycle aggregation (signed net quantity)             |
//+------------------------------------------------------------------+
void ResetLifecycle(PositionLifecycle &st)
{
   st.netQty = 0.0;
   st.openQty = 0.0;
   st.closedQty = 0.0;
   st.closedNotional = 0.0;
   st.totalOpenedQty = 0.0;
   st.totalEntryNotional = 0.0;
   st.avgEntry = 0.0;
   st.gross = 0.0;
   st.fee = 0.0;
   st.swap = 0.0;
   st.netPnl = 0.0;
   st.sl = 0.0;
   st.tp = 0.0;
   st.hasSl = false;
   st.hasTp = false;
   st.firstIsLong = true;
   st.openedSec = 0;
   st.openedMs = 0;
   st.closedSec = 0;
   st.closedMs = 0;
   st.dealCount = 0;
   st.exitCount = 0;
   st.execIdsList = "";
   st.exitsList = "";
}

// Rebuilds a position lifecycle using running signed net quantity so DEAL_ENTRY_INOUT
// reversals close existing volume and open opposite volume instead of always closing flat.
bool BuildPositionLifecycle(long posId, PositionLifecycle &st)
{
   ResetLifecycle(st);
   if(posId == 0)
      return false;

   if(!HistorySelectByPosition(posId))
   {
      if(!HistorySelect(0, TimeCurrent() + 60))
         return false;
      if(!HistorySelectByPosition(posId))
         return false;
   }

   int posDeals = HistoryDealsTotal();
   if(posDeals <= 0)
      return false;

   for(int d = 0; d < posDeals; d++)
   {
      ulong t = HistoryDealGetTicket(d);
      if(t == 0) continue;
      long dt = HistoryDealGetInteger(t, DEAL_TYPE);
      if(dt != DEAL_TYPE_BUY && dt != DEAL_TYPE_SELL) continue;
      long en = HistoryDealGetInteger(t, DEAL_ENTRY);
      if(en != DEAL_ENTRY_IN && en != DEAL_ENTRY_OUT &&
         en != DEAL_ENTRY_INOUT && en != DEAL_ENTRY_OUT_BY) continue;

      bool isBuy = (dt == DEAL_TYPE_BUY);
      double v = HistoryDealGetDouble(t, DEAL_VOLUME);
      double p = HistoryDealGetDouble(t, DEAL_PRICE);
      double c = MathAbs(HistoryDealGetDouble(t, DEAL_COMMISSION));
      double sw = HistoryDealGetDouble(t, DEAL_SWAP);
      double pr = HistoryDealGetDouble(t, DEAL_PROFIT);
      double dsl = HistoryDealGetDouble(t, DEAL_SL);
      double dtp = HistoryDealGetDouble(t, DEAL_TP);
      datetime ts = (datetime)HistoryDealGetInteger(t, DEAL_TIME);
      long tms = HistoryDealGetInteger(t, DEAL_TIME_MSC);

      st.gross += pr;
      st.fee += c;
      st.swap += sw;
      if(dsl > 0) { st.sl = dsl; st.hasSl = true; }
      if(dtp > 0) { st.tp = dtp; st.hasTp = true; }

      double netBefore = st.netQty;
      double closVol = 0.0;
      double openVol = 0.0;
      if(netBefore > 0.0000001 && !isBuy)
      {
         closVol = MathMin(v, netBefore);
         openVol = v - closVol;
      }
      else if(netBefore < -0.0000001 && isBuy)
      {
         closVol = MathMin(v, -netBefore);
         openVol = v - closVol;
      }
      else
      {
         openVol = v;
      }

      // 1) Close existing volume first (keeps avg entry of remaining same-side position).
      if(closVol > 0.0000001)
      {
         double closSign = isBuy ? 1.0 : -1.0;
         st.netQty += closSign * closVol;
         st.closedQty += closVol;
         st.closedNotional += closVol * p;
         if(MathAbs(st.netQty) <= 0.0000001)
         {
            st.netQty = 0.0;
            st.avgEntry = 0.0;
         }
         if(ts >= st.closedSec)
         {
            st.closedSec = ts;
            st.closedMs = tms;
         }
         if(st.exitCount > 0) st.exitsList += ",";
         st.exitsList += StringFormat("{\\\"executionId\\\":\\\"mt5-%I64u\\\",\\\"grossPnl\\\":\\\"%.4f\\\",\\\"quantity\\\":\\\"%.8f\\\"}", t, pr, closVol);
         st.exitCount++;
      }

      // 2) Open any new/opposite volume after closing (resets avg entry after a full flip).
      if(openVol > 0.0000001)
      {
         if(st.openedSec == 0 || ts < st.openedSec)
         {
            st.openedSec = ts;
            st.openedMs = tms;
            st.firstIsLong = isBuy;
         }
         double openSign = isBuy ? 1.0 : -1.0;
         double remainingAbs = MathAbs(st.netQty);
         if(remainingAbs <= 0.0000001)
         {
            st.avgEntry = p;
            st.netQty = openSign * openVol;
         }
         else
         {
            st.avgEntry = (st.avgEntry * remainingAbs + p * openVol) / (remainingAbs + openVol);
            st.netQty += openSign * openVol;
         }
         st.totalOpenedQty += openVol;
         st.totalEntryNotional += openVol * p;
      }

      if(st.dealCount > 0) st.execIdsList += ",";
      st.execIdsList += StringFormat("\\\"mt5-%I64u\\\"", t);
      st.dealCount++;
   }

   st.openQty = MathAbs(st.netQty);
   if(st.openQty <= 0.0000001)
   {
      st.openQty = 0.0;
      st.netQty = 0.0;
   }
   st.netPnl = st.gross - st.fee + st.swap;
   return (st.dealCount > 0);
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
   // g_userId is validated in OnInit; every write must carry an explicit user_id.
   return StringFormat("\"user_id\":\"%s\",", EscapeJson(g_userId));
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
      "\"profit_calc_method\":\"fifo\",\"auto_sync\":true,\"last_sync_at\":\"%s\",\"created_at\":\"%s\",\"updated_at\":\"%s\"}]",
      EscapeJson(InpAccountId),
      UserIdField(),
      EscapeJson(InpAccountName),
      EscapeJson(InpBrokerName),
      EscapeJson(InpAccountCurrency),
      balance,
      nowIso,
      nowIso,
      nowIso
   );
   return SupabasePost("/rest/v1/accounts", json);
}

//+------------------------------------------------------------------+
//| Push execution and position snapshot independently                  |
//+------------------------------------------------------------------+
bool ProcessDeal(ulong dealTicket, bool requireClosed = false)
{
   long dealType = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   if(dealType != DEAL_TYPE_BUY && dealType != DEAL_TYPE_SELL)
      return false; // Skip balance/credit entries

   long entryType = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   if(entryType != DEAL_ENTRY_IN &&
      entryType != DEAL_ENTRY_OUT &&
      entryType != DEAL_ENTRY_INOUT &&
      entryType != DEAL_ENTRY_OUT_BY)
      return false;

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
   bool executionOk = SupabasePost("/rest/v1/executions", execJson);
   if(!executionOk)
   {
      QueueDeal(dealTicket);
      PrintFormat("[TradeJournal] Execution %I64u queued for retry. Sending position separately.", dealTicket);
   }

   // 2. Always rebuild full position lifecycle from MT5 history so closed trades are never stuck as "open"
   string tradeKey = StringFormat("mt5_%s_%I64d", InpAccountId, positionId);
   PositionLifecycle lc;
   if(!BuildPositionLifecycle(positionId, lc))
   {
      PrintFormat("[TradeJournal] HISTORY WARNING: Cannot select/build history for position %I64d; trade snapshot skipped.", positionId);
      QueueDeal(dealTicket);
      return false;
   }

   bool openedFromHistory = (lc.openedSec > 0);
   long openedSec = openedFromHistory ? (long)lc.openedSec : dealTimeSec;
   long openedMs  = openedFromHistory ? lc.openedMs : dealTimeMs;
   long closedSec = (lc.closedSec > 0) ? (long)lc.closedSec : dealTimeSec;
   long closedMs  = (lc.closedSec > 0) ? lc.closedMs : dealTimeMs;

   double entryQty = (lc.totalOpenedQty > 0.0000001) ? lc.totalOpenedQty : volume;
   double openQty  = lc.openQty;
   double avgEntry = price;
   if(openQty > 0.0000001 && lc.avgEntry > 0.0)
      avgEntry = lc.avgEntry;
   else if(lc.totalOpenedQty > 0.0000001)
      avgEntry = lc.totalEntryNotional / lc.totalOpenedQty;
   double avgExit  = (lc.closedQty > 0.0000001) ? (lc.closedNotional / lc.closedQty) : price;
   double totalGross = lc.gross;
   double totalFee   = lc.fee;
   double totalSwap  = lc.swap;
   double netPnl     = lc.netPnl;
   long durationMs   = (closedMs >= openedMs) ? (closedMs - openedMs) : 0;

   string status = "open";
   if(openQty <= 0.0000001 && lc.closedQty > 0.0000001)
   {
      if(MathAbs(netPnl) <= 0.000001) status = "breakeven";
      else status = (netPnl > 0) ? "win" : "loss";
   }

   // Do not publish an incomplete history as open after the terminal has closed it.
   if(status == "open" && (requireClosed || !IsPositionOpenInTerminal(positionId)))
   {
      QueueDeal(dealTicket);
      PrintFormat("[TradeJournal] Awaiting complete history for %s (remaining %.8f).", tradeKey, openQty);
      return false;
   }

   bool isLong;
   if(openQty > 0.0000001)
      isLong = (lc.netQty > 0.0);
   else
      isLong = lc.firstIsLong;

   int    dealCount = lc.dealCount;
   string execIdsList = lc.execIdsList;
   string exitsList = lc.exitsList;
   double lastSl = lc.hasSl ? lc.sl : 0.0;
   double lastTp = lc.hasTp ? lc.tp : 0.0;

   string direction = isLong ? "long" : "short";
   string openedIso = FormatIsoUtc(ServerToUtc((datetime)openedSec));
   string closedIso = (status != "open") ? FormatIsoUtc(ServerToUtc((datetime)closedSec)) : "";
   string nowIso    = IsoUtcNow();
   string slField   = (lastSl > 0) ? StringFormat(",\"stop_loss\":\"%.8f\"", lastSl) : "";
   string tpField   = (lastTp > 0) ? StringFormat(",\"profit_target\":\"%.8f\"", lastTp) : "";

   string tradeJson;
   if(StringLen(closedIso) > 0)
   {
      tradeJson = StringFormat(
         "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\",\"asset_class\":\"%s\","
         "\"direction\":\"%s\",\"status\":\"%s\",\"opened_at\":\"%s\",\"closed_at\":\"%s\",\"updated_at\":\"%s\","
         "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\",\"avg_exit\":\"%.8f\","
         "\"gross_pnl\":\"%.4f\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
         "\"duration_ms\":%I64d,\"execution_count\":%d,\"execution_ids_json\":\"[%s]\",\"exits_json\":\"[%s]\"%s%s}]",
         EscapeJson(tradeKey), UserIdField(), EscapeJson(InpAccountId), EscapeJson(symbol), assetClass,
         direction, status, openedIso, closedIso, nowIso,
         entryQty, openQty, avgEntry, avgExit,
         totalGross, totalFee, totalSwap, netPnl,
         durationMs, dealCount, execIdsList, exitsList, slField, tpField
      );
   }
   else
   {
      tradeJson = StringFormat(
         "[{\"key\":\"%s\",%s\"account_id\":\"%s\",\"symbol\":\"%s\",\"asset_class\":\"%s\","
         "\"direction\":\"%s\",\"status\":\"open\",\"opened_at\":\"%s\",\"updated_at\":\"%s\","
         "\"quantity\":\"%.8f\",\"open_quantity\":\"%.8f\",\"avg_entry\":\"%.8f\","
         "\"gross_pnl\":\"%.4f\",\"fees\":\"%.4f\",\"swap\":\"%.4f\",\"net_pnl\":\"%.4f\","
         "\"execution_count\":%d,\"execution_ids_json\":\"[%s]\",\"exits_json\":\"[%s]\"%s%s}]",
         EscapeJson(tradeKey), UserIdField(), EscapeJson(InpAccountId), EscapeJson(symbol), assetClass,
         direction, openedIso, nowIso,
         entryQty, openQty, avgEntry,
         totalGross, totalFee, totalSwap, netPnl,
         dealCount, execIdsList, exitsList, slField, tpField
      );
   }
   bool tradeOk = SupabasePost("/rest/v1/trades", tradeJson);
   if(!tradeOk)
   {
      QueueDeal(dealTicket);
      PrintFormat("[TradeJournal] Trade upsert failed for %s. Queued deal %I64u.", tradeKey, dealTicket);
      return false;
   }

   PrintFormat("[TradeJournal] Trade saved: %s status=%s open_qty=%.8f deal=%I64u execution=%s",
               tradeKey, status, openQty, dealTicket, executionOk ? "saved" : "pending");
   return true;
}

//+------------------------------------------------------------------+
//| Auth / token refresh helpers                                     |
//+------------------------------------------------------------------+
string BuildBaseUrl()
{
   string base = g_supabaseUrl;
   int len = StringLen(base);
   while(len > 0 && StringSubstr(base, len - 1, 1) == "/")
   {
      base = StringSubstr(base, 0, len - 1);
      len--;
   }
   return base;
}

string BuildAuthHeaders(string preferValue, bool includeJsonContentType)
{
   string headers = "apikey: " + g_anonKey + "\r\n" +
                    "Authorization: Bearer " + g_userAccessToken + "\r\n";
   if(includeJsonContentType)
      headers += "Content-Type: application/json\r\n";
   if(StringLen(preferValue) > 0)
      headers += "Prefer: " + preferValue + "\r\n";
   return headers;
}

bool IsAccessTokenExpiring()
{
   if(g_tokenExpiresAt == 0) return false;
   return ((long)TimeGMT() + 60 >= (long)g_tokenExpiresAt);
}

// Read only direct fields so nested identities and metadata cannot supply the UID.
int AuthField(string json, string field)
{
   int depth = 0;
   int n = StringLen(json);
   for(int i = 0; i < n; i++)
   {
      ushort c = StringGetCharacter(json, i);
      if(c == '{' || c == '[') depth++;
      else if(c == '}' || c == ']') depth--;
      else if(c == 34)
      {
         int start = ++i;
         while(i < n && StringGetCharacter(json, i) != 34)
         {
            if(StringGetCharacter(json, i) == 92) i++;
            i++;
         }
         if(depth != 1 || i >= n || StringSubstr(json, start, i-start) != field) continue;
         int j = i+1;
         while(j < n && StringGetCharacter(json, j) <= 32) j++;
         if(j >= n || StringGetCharacter(json, j) != ':') continue;
         j++;
         while(j < n && StringGetCharacter(json, j) <= 32) j++;
         if(j < n) return j;
      }
   }
   return -1;
}

string AuthString(string json, string field)
{
   int pos = AuthField(json, field);
   if(pos < 0 || StringGetCharacter(json, pos) != 34) return "";
   int end = StringFind(json, "\"", pos+1);
   if(end <= pos+1) return "";
   string value = StringSubstr(json, pos+1, end-pos-1);
   if(StringFind(value, "\\") >= 0 || StringFind(value, "\r") >= 0 || StringFind(value, "\n") >= 0)
      return "";
   return value;
}

bool ApplySession(string resp)
{
   string access = AuthString(resp, "access_token");
   string refresh = AuthString(resp, "refresh_token");
   int start = AuthField(resp, "user");
   if(start < 0 || StringGetCharacter(resp, start) != '{') return false;
   int end = FindJsonObjectEnd(resp, start);
   if(end < 0) return false;
   string uid = AuthString(StringSubstr(resp, start, end-start+1), "id");
   if(access == "" || refresh == "" || !IsUuidLike(uid)) return false;
   if(g_userId != "" && g_userId != uid)
   {
      Print("[TradeJournal] Account mismatch. Check InpUserId and the Supabase login.");
      return false;
   }
   long ttl = ExtractJsonLong(resp, "expires_in");
   g_userId = uid;
   g_userAccessToken = access;
   g_userRefreshToken = refresh;
   g_tokenExpiresAt = (ttl > 0) ? (datetime)(TimeGMT() + ttl) : 0;
   return true;
}

bool RequestSession(bool login)
{
   string grant = login ? "password" : "refresh_token";
   string url = BuildBaseUrl() + "/auth/v1/token?grant_type=" + grant;
   string headers = "apikey: " + g_anonKey + "\r\nContent-Type: application/json\r\nAccept: application/json\r\n";
   string body;
   if(login)
      body = StringFormat("{\"email\":\"%s\",\"password\":\"%s\"}", EscapeJson(TrimString(InpEmail)), EscapeJson(InpPassword));
   else
      body = StringFormat("{\"refresh_token\":\"%s\"}", EscapeJson(g_userRefreshToken));

   char data[], result[];
   int bytes = StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8);
   if(bytes <= 1 || ArrayResize(data, bytes-1) < 0) return false;
   string resultHeaders;
   ResetLastError();
   int status = WebRequest("POST", url, headers, 15000, data, result, resultHeaders);
   if(status < 200 || status >= 300)
   {
      PrintFormat("[TradeJournal] Supabase %s failed (HTTP %d, MT5 %d).", grant, status, GetLastError());
      if(!login && (status == 400 || status == 401) && TrimString(InpEmail) != "")
         return RequestSession(true);
      return false;
   }
   if(!ApplySession(CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8)))
   {
      Print("[TradeJournal] Invalid Supabase session. Sync stopped for this request.");
      return false;
   }
   Print(login ? "[TradeJournal] Supabase signed in." : "[TradeJournal] Session refreshed.");
   return true;
}

bool RefreshAccessToken()
{
   if(g_userRefreshToken == "" || TimeGMT() < g_nextRefreshAttempt) return false;
   g_nextRefreshAttempt = TimeGMT() + 30;
   if(!RequestSession(false)) return false;
   g_nextRefreshAttempt = 0;
   return true;
}

//+------------------------------------------------------------------+
//| HTTP POST helper (Supabase PostgREST upsert)                     |
//+------------------------------------------------------------------+
bool SupabasePost(string path, string jsonBody)
{
   string url = BuildBaseUrl() + path;

   char postData[];
   int bytes = StringToCharArray(jsonBody, postData, 0, WHOLE_ARRAY, CP_UTF8);
   if(bytes > 0) ArrayResize(postData, bytes - 1); // Strip trailing null byte

   int maxAttempts = 3;
   bool authRefreshed = false;
   for(int attempt = 1; attempt <= maxAttempts; attempt++)
   {
      if(IsAccessTokenExpiring())
         RefreshAccessToken();
      string headers = BuildAuthHeaders("resolution=merge-duplicates,return=minimal", true);
      ResetLastError();
      char result[];
      string resultHeaders;
      int status = WebRequest("POST", url, headers, 10000, postData, result, resultHeaders);
      if(status >= 200 && status < 300)
         return true;

      string resp = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
      if(status == 401 && !authRefreshed && StringLen(g_userRefreshToken) > 0)
      {
         authRefreshed = true;
         if(RefreshAccessToken())
         {
            attempt--;
            continue;
         }
      }
      PrintFormat("[TradeJournal] HTTP %d on %s (attempt %d/%d, err %d): %s",
                  status, path, attempt, maxAttempts, GetLastError(), resp);
      if(attempt < maxAttempts)
         Sleep(500 * attempt);
   }
   return false;
}

bool SupabaseGet(string path, string &responseBody)
{
   responseBody = "";
   string url = BuildBaseUrl() + path;
   char emptyBody[];

   int maxAttempts = 2;
   bool authRefreshed = false;
   for(int attempt = 1; attempt <= maxAttempts; attempt++)
   {
      if(IsAccessTokenExpiring())
         RefreshAccessToken();
      string headers = BuildAuthHeaders("", false) + "Accept: application/json\r\n";
      ResetLastError();
      char result[];
      string resultHeaders;
      int status = WebRequest("GET", url, headers, 10000, emptyBody, result, resultHeaders);
      if(status >= 200 && status < 300)
      {
         responseBody = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
         return true;
      }
      string resp = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
      if(status == 401 && !authRefreshed && StringLen(g_userRefreshToken) > 0)
      {
         authRefreshed = true;
         if(RefreshAccessToken())
         {
            attempt--;
            continue;
         }
      }
      PrintFormat("[TradeJournal] GET %s failed with HTTP %d (attempt %d/%d, err %d): %s",
                  path, status, attempt, maxAttempts, GetLastError(), resp);
      if(attempt < maxAttempts)
         Sleep(500 * attempt);
   }
   return false;
}

bool SupabaseDelete(string path)
{
   string url = BuildBaseUrl() + path;
   char emptyBody[];

   int maxAttempts = 2;
   bool authRefreshed = false;
   for(int attempt = 1; attempt <= maxAttempts; attempt++)
   {
      if(IsAccessTokenExpiring())
         RefreshAccessToken();
      string headers = BuildAuthHeaders("return=minimal", false);
      ResetLastError();
      char result[];
      string resultHeaders;
      int status = WebRequest("DELETE", url, headers, 10000, emptyBody, result, resultHeaders);
      if(status >= 200 && status < 300)
         return true;
      string resp = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
      if(status == 401 && !authRefreshed && StringLen(g_userRefreshToken) > 0)
      {
         authRefreshed = true;
         if(RefreshAccessToken())
         {
            attempt--;
            continue;
         }
      }
      PrintFormat("[TradeJournal] DELETE %s failed with HTTP %d (attempt %d/%d, err %d): %s",
                  path, status, attempt, maxAttempts, GetLastError(), resp);
      if(attempt < maxAttempts)
         Sleep(500 * attempt);
   }
   return false;
}

string UrlEncode(string s)
{
   string out = "";
   uchar bytes[];
   int n = StringToCharArray(s, bytes, 0, WHOLE_ARRAY, CP_UTF8);
   if(n > 0) ArrayResize(bytes, n - 1); // Strip trailing null terminator
   for(int i = 0; i < ArraySize(bytes); i++)
   {
      uchar b = bytes[i];
      if((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) ||
         b == 45 || b == 95 || b == 46 || b == 126)
         out += ShortToString((ushort)b);
      else
         out += StringFormat("%%%02X", (int)b);
   }
   return out;
}

// Finds the matching closing brace for an object starting at 'start',
// respecting JSON strings/escapes so values containing braces are not truncated.
int FindJsonObjectEnd(string json, int start)
{
   int n = StringLen(json);
   int depth = 0;
   bool inString = false;
   bool escaped = false;
   for(int i = start; i < n; i++)
   {
      ushort ch = StringGetCharacter(json, i);
      if(inString)
      {
         if(escaped) { escaped = false; continue; }
         if(ch == 92) { escaped = true; continue; } // backslash
         if(ch == 34) inString = false;             // quote
         continue;
      }
      if(ch == 34) { inString = true; continue; }
      if(ch == 123) depth++;                        // {
      else if(ch == 125)                            // }
      {
         depth--;
         if(depth <= 0) return i;
      }
   }
   return -1;
}

long ExtractJsonLong(string json, string fieldName)
{
   string label = "\"" + fieldName + "\"";
   int labelPos = StringFind(json, label);
   if(labelPos < 0) return 0;
   int colonPos = StringFind(json, ":", labelPos + StringLen(label));
   if(colonPos < 0) return 0;
   int n = StringLen(json);
   int i = colonPos + 1;
   while(i < n)
   {
      ushort c = StringGetCharacter(json, i);
      if(c == 32 || c == 9 || c == 10 || c == 13 || c == 34) i++;
      else break;
   }
   bool neg = false;
   if(i < n && StringGetCharacter(json, i) == 45) { neg = true; i++; }
   long value = 0;
   bool any = false;
   while(i < n)
   {
      ushort c = StringGetCharacter(json, i);
      if(c < 48 || c > 57) break;
      value = value * 10 + (long)(c - 48);
      any = true;
      i++;
   }
   if(!any) return 0;
   return neg ? -value : value;
}

//+------------------------------------------------------------------+
//| String / validation helpers                                      |
//+------------------------------------------------------------------+
string TrimString(string s)
{
   int n = StringLen(s);
   int start = 0;
   int end = n;
   while(start < end)
   {
      ushort c = StringGetCharacter(s, start);
      if(c == 32 || c == 9 || c == 10 || c == 13) start++;
      else break;
   }
   while(end > start)
   {
      ushort c = StringGetCharacter(s, end - 1);
      if(c == 32 || c == 9 || c == 10 || c == 13) end--;
      else break;
   }
   if(start == 0 && end == n) return s;
   return StringSubstr(s, start, end - start);
}

bool StartsWith(string s, string prefix)
{
   int plen = StringLen(prefix);
   return (StringLen(s) >= plen && StringSubstr(s, 0, plen) == prefix);
}

bool StartsWithLower(string s, string prefixLower)
{
   string lower = s;
   StringToLower(lower);
   return StartsWith(lower, prefixLower);
}

bool IsHexChar(ushort c)
{
   return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);
}

bool IsUuidLike(string s)
{
   int n = StringLen(s);
   if(n == 36)
   {
      for(int i = 0; i < n; i++)
      {
         ushort c = StringGetCharacter(s, i);
         if(i == 8 || i == 13 || i == 18 || i == 23)
         {
            if(c != 45) return false;
         }
         else if(!IsHexChar(c))
            return false;
      }
      return true;
   }
   if(n == 32)
   {
      for(int i = 0; i < n; i++)
      {
         if(!IsHexChar(StringGetCharacter(s, i)))
            return false;
      }
      return true;
   }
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
   string out = "";
   int n = StringLen(s);
   for(int i = 0; i < n; i++)
   {
      ushort c = StringGetCharacter(s, i);
      if(c == '\\' || c == '"')
      {
         out += "\\";
         out += ShortToString(c);
      }
      else if(c == '\n') out += "\\n";
      else if(c == '\r') out += "\\r";
      else if(c == '\t') out += "\\t";
      else if(c < 32)  { /* drop other control characters */ }
      else             out += ShortToString(c);
   }
   return out;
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
