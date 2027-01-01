/**
 * =============================================================================
 * CS:GO Project: names_rename.sp
 *
 * A player changed their launcher username while they are in a match
 * (19 Dec 2026). The host sends, over the server's remote console:
 *
 *   csgop_setname <steamid64> "<name>"
 *
 * The name must be inside one pair of quotes. The answer is one line:
 *
 *   csgop_setname: ok <steamid64>
 *   csgop_setname: no match is loaded          (the host may try again)
 *   csgop_setname: <steamid64> is not on a team in this match
 *   csgop_setname: refused, <why>
 *
 * Registered with RegServerCmd, so only the server console and the remote
 * console can run it, never a player.
 *
 * Only the NAME changes. The roster, the teams and their names, pauses, the
 * score and the results all go by Steam id and are not touched here.
 * =============================================================================
 */

void NamesRename_OnPluginStart() {
  RegServerCmd("csgop_setname", Command_SetName,
               "csgop_setname <steamid64> \"<name>\" - the host's own command: a player in this match has a new launcher username");
}

/**
 * The same cleaning a username gets on its way into the match config (the
 * host's sanitize_name and kv_escape): the separators : | , = and line breaks
 * become a space, quotes and backslashes are dropped, the ends are trimmed.
 * Any other control character becomes a space too, and a name cut short by
 * the buffer never ends in half a letter.
 */
static void NamesRename_Clean(char[] name) {
  int to = 0;
  for (int from = 0; name[from] != '\0'; from++) {
    int c = name[from] & 0xFF;
    if (c == '"' || c == '\\') {
      continue;
    }
    if (c < 0x20 || c == 0x7F || c == ':' || c == '|' || c == ',' || c == '=') {
      c = ' ';
    }
    name[to++] = view_as<char>(c);
  }
  name[to] = '\0';

  // The last letter: step back over its following bytes to its first byte,
  // and drop it if fewer bytes are there than the first one promises.
  int start = to - 1;
  while (start > 0 && (name[start] & 0xC0) == 0x80) {
    start--;
  }
  if (start >= 0) {
    int lead = name[start] & 0xFF;
    int need = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1;
    if (to - start != need) {
      name[start] = '\0';
    }
  }
  TrimString(name);
}

static bool NamesRename_IsSteamId64(const char[] text) {
  int length = strlen(text);
  for (int i = 0; i < length; i++) {
    if (text[i] < '0' || text[i] > '9') {
      return false;
    }
  }
  return length == 17;
}

// Command from the host: this player's name is such and such.
public Action Command_SetName(int args) {
  if (args != 2) {
    PrintToServer("csgop_setname: refused, usage: csgop_setname <steamid64> \"<name>\"");
    return Plugin_Handled;
  }
  // Room for more than a Steam id, so a longer number is refused, not cut.
  char auth[AUTH_LENGTH], name[MAX_NAME_LENGTH];
  GetCmdArg(1, auth, sizeof(auth));
  GetCmdArg(2, name, sizeof(name));
  if (!NamesRename_IsSteamId64(auth)) {
    PrintToServer("csgop_setname: refused, that is not a SteamID64");
    return Plugin_Handled;
  }
  NamesRename_Clean(name);
  if (name[0] == '\0') {
    PrintToServer("csgop_setname: refused, the name is empty");
    return Plugin_Handled;
  }
  if (g_GameState == ContState_None) {
    PrintToServer("csgop_setname: no match is loaded");
    return Plugin_Handled;
  }
  if (GetAuthRosterTeam(auth) == ContTeam_None) {
    PrintToServer("csgop_setname: %s is not on a team in this match", auth);
    return Plugin_Handled;
  }

  char before[MAX_NAME_LENGTH];
  bool known = Names_GetLauncherName(auth, before, sizeof(before));
  if (known && StrEqual(before, name)) {
    // Already called that: nothing is renamed, stored or logged.
    PrintToServer("csgop_setname: ok %s", auth);
    return Plugin_Handled;
  }

  Names_SetLauncherName(auth, name);
  g_PlayerNames.SetString(auth, name);

  // Nobody's chat says "X changed name to Y" for this.
  int client = FindClientByAuth(auth);
  g_NameQuiet = true;
  if (client != -1) {
    Names_EnforceClient(client);
  }
  g_NameQuiet = false;

  LogMessage("[CS:GO Project] %s is now called \"%s\" (was \"%s\").", auth, name, known ? before : "");
  PrintToServer("csgop_setname: ok %s", auth);
  return Plugin_Handled;
}
