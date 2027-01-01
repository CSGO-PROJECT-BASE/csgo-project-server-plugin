/**
 * =============================================================================
 * Chat log for abusive chat reports (9 Dec 2026)
 *
 * Every chat line a real player sends (all chat and team chat) goes to the
 * host in small batches. When somebody is reported for abusive text chat in
 * the launcher (or with an in-game !report about chat), the host copies that
 * player's newest messages onto the report, so staff can read what was said
 * in the admin Reports tab.
 *
 *  - Silent commands (lines starting with /) are left out: nobody saw them.
 *  - Bots are left out.
 *  - Sent every CHATLOG_SEND_SECONDS, sooner when the batch gets big, and
 *    when the map ends. Sent straight to csgop_remote_log_url (the host only
 *    takes it from a game server), NOT through SendRemoteEvent, so chat never
 *    fills the local event log the restart watcher reads.
 *  - The host keeps the lines for 7 days. A report keeps its own copy.
 *  - csgop_chat_log 0 turns it off.
 * =============================================================================
 */

#define CHATLOG_SEND_SECONDS 15.0
#define CHATLOG_BATCH_BYTES 5000
#define CHATLOG_MAX_LINES 40

ConVar g_ChatLogCvar;
char g_ChatLogBatch[6144];
int g_ChatLogLines = 0;

void ChatLog_OnPluginStart() {
  g_ChatLogCvar = CreateConVar("csgop_chat_log", "1",
                               "Send players' chat lines to the host so staff can read them on abusive chat reports (kept 7 days). 0 = off.",
                               FCVAR_NONE, true, 0.0, true, 1.0);
  g_ChatLogBatch[0] = '\0';
  g_ChatLogLines = 0;
  // Repeats through map changes (no TIMER_FLAG_NO_MAPCHANGE).
  CreateTimer(CHATLOG_SEND_SECONDS, ChatLog_Timer, _, TIMER_REPEAT);
}

public Action ChatLog_Timer(Handle timer) {
  ChatLog_Send();
  return Plugin_Continue;
}

void ChatLog_OnMapEnd() {
  ChatLog_Send();
}

void ChatLog_OnPluginEnd() {
  ChatLog_Send();
}

/**
 * Called from OnClientSayCommand once the line is known to go through.
 */
void ChatLog_OnSay(int client, const char[] command, const char[] sArgs) {
  if (g_ChatLogCvar == null || !g_ChatLogCvar.BoolValue) {
    return;
  }
  if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client)) {
    return;
  }

  char text[256];
  strcopy(text, sizeof(text), sArgs);
  StripQuotes(text);
  TrimString(text);
  if (text[0] == '\0' || text[0] == '/') {
    return;
  }

  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return;
  }
  char name[MAX_NAME_LENGTH];
  GetClientName(client, name, sizeof(name));

  char escName[MAX_NAME_LENGTH * 2], escText[512];
  JsonEscape(name, escName, sizeof(escName));
  JsonEscape(text, escText, sizeof(escText));
  bool teamOnly = StrEqual(command, "say_team", false);

  char entry[800];
  Format(entry, sizeof(entry),
         "{\"steamid64\": \"%s\", \"name\": \"%s\", \"team\": %d, \"at\": %d, \"text\": \"%s\"}",
         auth, escName, teamOnly ? 1 : 0, GetTime(), escText);

  // No room for this one: send what is waiting first.
  if (g_ChatLogLines > 0 && strlen(g_ChatLogBatch) + strlen(entry) + 2 > CHATLOG_BATCH_BYTES) {
    ChatLog_Send();
  }
  if (g_ChatLogLines > 0) {
    StrCat(g_ChatLogBatch, sizeof(g_ChatLogBatch), ", ");
  }
  StrCat(g_ChatLogBatch, sizeof(g_ChatLogBatch), entry);
  g_ChatLogLines++;
  if (g_ChatLogLines >= CHATLOG_MAX_LINES) {
    ChatLog_Send();
  }
}

/**
 * Sends the waiting lines as one "chat_lines" event and empties the batch.
 */
void ChatLog_Send() {
  if (g_ChatLogLines == 0) {
    return;
  }
  char url[512];
  g_RemoteLogURLCvar.GetString(url, sizeof(url));
  if (strlen(url) > 0) {
    char escMatch[128];
    JsonEscape(g_MatchID, escMatch, sizeof(escMatch));
    char mapName[PLATFORM_MAX_PATH], escMap[128];
    GetCurrentMap(mapName, sizeof(mapName));
    JsonEscape(mapName, escMap, sizeof(escMap));

    char payload[7168];
    Format(payload, sizeof(payload),
           "{\"event\": \"chat_lines\", \"matchid\": \"%s\", \"map\": \"%s\", \"timestamp\": %d, \"lines\": [%s]}",
           escMatch, escMap, GetTime(), g_ChatLogBatch);
    PostJsonToUrl(url, payload, false);
  }
  g_ChatLogBatch[0] = '\0';
  g_ChatLogLines = 0;
}
