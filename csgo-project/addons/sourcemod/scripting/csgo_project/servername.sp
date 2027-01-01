/**
 * =============================================================================
 * CS:GO Project — servername.sp
 *
 * The server's name (the hostname shown in the server browser and in game),
 * 11 Nov 2026. Always in the owner's format:
 *
 *   .gg/your-invite | 5v5 - <match id>      a normal 5v5 matchmaking match
 *   .gg/your-invite | WM - <match id>       Wingman
 *   .gg/your-invite | CUP - <match id>      the Weekly Cup
 *   .gg/your-invite | LEAGUE - <match id>   League
 *   .gg/your-invite | MAJOR - <match id>    the Major
 *   .gg/your-invite | DM                    the deathmatch server
 *   .gg/your-invite | CASUAL                a casual server
 *   .gg/your-invite | 5v5 - Waiting for match
 *                       a match server with no match loaded: the mode it runs
 *                       (csgop_server_mode, or else the mode of the last match
 *                       it had), or just "| Waiting for match" when not known.
 *
 * The match id is the host's lobby id. The mode comes from the match config's
 * "kind" key (sent by the host since 11 Nov 2026); a config without one is
 * worked out from "mode" and "team_match". The honour duel server's name is
 * set by the Honour Duels plugin ("| DUEL"), which unloads this plugin there.
 *
 * Set through the hostname cvar itself, never through a console line, so
 * nothing in a match id can turn into a command. Put back after every map's
 * configs have run (server.cfg sets its own hostname), when a match loads and
 * when the server goes back to having no match. Cut to 63 bytes, the most the
 * server browser takes.
 * =============================================================================
 */

#define SERVERNAME_PREFIX ".gg/your-invite"
#define SERVERNAME_MAX_BYTES 63
#define SERVERNAME_KIND_LENGTH 16

ConVar g_ServerModeCvar;
char g_ServerNameKinds[][] = {"WM", "CUP", "LEAGUE", "MAJOR"};
// The mode of the match loaded now (empty when none), and of the last match
// this server had since the plugin loaded.
char g_MatchKind[SERVERNAME_KIND_LENGTH];
char g_LastMatchKind[SERVERNAME_KIND_LENGTH];

void ServerName_OnPluginStart() {
  g_ServerModeCvar = CreateConVar("csgop_server_mode", "",
      "The mode this match server usually runs, for its name while it waits for a match: "
      ... "5v5, WM, CUP, LEAGUE or MAJOR. Empty = the mode of the last match it had.");
}

/**
 * Reads the match config's "kind" (5v5, WM, CUP, LEAGUE or MAJOR). Called from
 * LoadMatchConfig with the KeyValues on the top level, after the mode and
 * team_match are known. Anything else falls back to the mode.
 */
void ServerName_ReadMatchKv(KeyValues kv) {
  bool leagueMatch = kv.GetNum("team_match", 0) != 0;
  char kind[SERVERNAME_KIND_LENGTH];
  kv.GetString("kind", kind, sizeof(kind), "");
  TrimString(kind);
  if (!ServerName_KnownKind(kind)) {
    if (leagueMatch) {
      strcopy(kind, sizeof(kind), "LEAGUE");
    } else if (IsWingman()) {
      strcopy(kind, sizeof(kind), "WM");
    } else {
      strcopy(kind, sizeof(kind), "5v5");
    }
  }
  strcopy(g_MatchKind, sizeof(g_MatchKind), kind);
  strcopy(g_LastMatchKind, sizeof(g_LastMatchKind), kind);
}

/** Puts the "5v5" spelling right whatever the case it came in. */
static bool ServerName_KnownKind(char[] kind) {
  if (StrEqual(kind, "5v5", false)) {
    strcopy(kind, SERVERNAME_KIND_LENGTH, "5v5");
    return true;
  }
  for (int i = 0; i < sizeof(g_ServerNameKinds); i++) {
    if (StrEqual(kind, g_ServerNameKinds[i], false)) {
      strcopy(kind, SERVERNAME_KIND_LENGTH, g_ServerNameKinds[i]);
      return true;
    }
  }
  return false;
}

/** Called from ResetMatchData: no match is loaded any more. */
void ServerName_OnMatchReset() {
  g_MatchKind[0] = '\0';
}

/** Only letters, digits and - _ . from a match id: it is shown, never run. */
static void ServerName_CleanId(const char[] id, char[] out, int maxlen) {
  int length = 0;
  for (int i = 0; id[i] != '\0' && length < maxlen - 1; i++) {
    int c = id[i];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
        c == '-' || c == '_' || c == '.') {
      out[length++] = id[i];
    }
  }
  out[length] = '\0';
}

/** Works out the name this server should have right now and sets it. */
void ServerName_Apply() {
  // The honour duel server is named by the Honour Duels plugin ("| DUEL").
  ConVar duels = FindConVar("hd_enable");
  if (duels != null && duels.BoolValue) {
    return;
  }
  char name[128];
  char funTitle[32];
  Fun_Title(funTitle, sizeof(funTitle));
  if (funTitle[0] != '\0') {
    Format(name, sizeof(name), "%s | FUN - %s", SERVERNAME_PREFIX, funTitle);
  } else if (DM_IsOn()) {
    Format(name, sizeof(name), "%s | DM", SERVERNAME_PREFIX);
  } else if (Casual_IsOn()) {
    Format(name, sizeof(name), "%s | CASUAL", SERVERNAME_PREFIX);
  } else if (g_GameState != ContState_None && g_MatchKind[0] != '\0') {
    char id[64];
    ServerName_CleanId(g_MatchID, id, sizeof(id));
    if (id[0] == '\0') {
      strcopy(id, sizeof(id), "match");
    }
    Format(name, sizeof(name), "%s | %s - %s", SERVERNAME_PREFIX, g_MatchKind, id);
  } else {
    char usual[SERVERNAME_KIND_LENGTH];
    g_ServerModeCvar.GetString(usual, sizeof(usual));
    TrimString(usual);
    if (!ServerName_KnownKind(usual)) {
      strcopy(usual, sizeof(usual), g_LastMatchKind);
    }
    if (usual[0] != '\0') {
      Format(name, sizeof(name), "%s | %s - Waiting for match", SERVERNAME_PREFIX, usual);
    } else {
      Format(name, sizeof(name), "%s | Waiting for match", SERVERNAME_PREFIX);
    }
  }
  // Everything above is plain ASCII, so a byte cut cannot split a character.
  if (strlen(name) > SERVERNAME_MAX_BYTES) {
    name[SERVERNAME_MAX_BYTES] = '\0';
  }
  ConVar hostname = FindConVar("hostname");
  if (hostname == null) {
    return;
  }
  char current[128];
  hostname.GetString(current, sizeof(current));
  if (!StrEqual(current, name)) {
    hostname.SetString(name);
  }
}
