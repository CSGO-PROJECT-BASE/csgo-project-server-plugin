/**
 * team_league_branding.sp — League (5v5 team mode) scoreboard
 * branding for the CS:GO Project SourceMod plugin.
 *
 * Applied to the plugin on 22 Sep 2026 (release 2.4). The hooks are listed in
 * docs/TEAM_MODE_PLUGIN.md in the launcher folder.
 *
 * What it does, only when the match config carries "team_match" "1":
 *   * mp_teamname_1/2  <- the two teams' real names ("name" on each team
 *                        section), re-applied on every side swap so the name
 *                        follows the team, not the side.
 *   * mp_teamlogo_1/2  <- "logo" on each team section ("cl_<teamId>"); the
 *                        launcher has already written that image on every
 *                        client (materials/panorama/images/tournaments/teams/
 *                        cl_<id>.svg + .png, resource/flash/econ/tournaments/
 *                        teams/cl_<id>.png). Absent when the team has no logo.
 *   * mp_teammatchstat_1/2 <- "League" under the name (optional,
 *                        csgop_league_matchstat).
 *   * every roster player's CLAN TAG <- "tag" of their team, via
 *                        CS_SetClientClanTag; re-applied on connect, on any
 *                        userinfo change and on side swap; cleared at reset.
 *                        Locked (2 Nov 2026): the game reads
 *                        the player's own clan tag AFTER our settings-change
 *                        call, and can set it again later on, so the team tag
 *                        is put back the next frame, again 0.3 seconds later,
 *                        and a check every second puts back any tag that has
 *                        been changed. Players with no team (staff watching)
 *                        are kept on no tag. Normal and Wingman matches are
 *                        not touched.
 *
 * 11 Nov 2026: the team names go on the scoreboard in EVERY
 * match, not only League -- in matchmaking they are "Team <captain>"
 * from the host. Normal and Wingman matches get the names only (no logo, no
 * line under the name, no clan tags). The name put on the scoreboard is made
 * safe first: no control characters, quotes, semicolons, backslashes or
 * braces, and cut to 31 bytes (the game keeps 32 with the end marker) without
 * splitting a character. The names are taken off the scoreboard again when
 * the server goes back to having no match.
 *
 * Which cvar slot is which side: mp_teamname_1 is NOT "the CT side". The
 * engine shows slot 1 on the CT side in a half it considers unswitched and
 * on the T side in a half it considers switched (cs_gamerules.cpp
 * UpdateTeamClanNames 4489-4511 with AreTeamsPlayingSwitchedSides 17958:
 * switched = the second half of regulation, and the second half of every
 * even-numbered overtime). It never swaps the cvar values at halftime
 * (HandleSwapTeams 12518 is only the mp_swapteams command). So the cvars
 * are set for the half being played: the team that has to show on CT gets
 * slot 1 in an unswitched half and slot 2 in a switched one. Re-applying
 * them "per current side" at every halftime, as this file did until 27 Sep
 * 2026, cancelled the engine's own flip and the names stayed put.
 */

#define BRANDING_CT_SLOT 1
#define BRANDING_T_SLOT  2
// The game keeps a team's scoreboard name in 32 bytes, the end marker included.
#define BRANDING_SCOREBOARD_NAME_BYTES 31
#define BRANDING_TAG_LENGTH  16
#define BRANDING_LOGO_LENGTH 64

char g_TeamTags[2][BRANDING_TAG_LENGTH];
char g_TeamLogos[2][BRANDING_LOGO_LENGTH];
bool g_LeagueMatch = false;
// True while a loaded match's team names are on the scoreboard (11 Nov 2026).
bool g_TeamNamesShown = false;
ConVar g_LeagueMatchStatCvar;

void Branding_OnPluginStart() {
  g_LeagueMatchStatCvar = CreateConVar("csgop_league_matchstat", "League",
      "Text shown under each team name on the scoreboard in a League match (\"\" = none).");
  // Clan tag lock: once a second, put back any league tag a player changed.
  // No map change flag, so it keeps running from map to map.
  CreateTimer(1.0, Timer_Branding_LockClanTags, _, TIMER_REPEAT);
}

/** Called from LoadTeamDataFromKv with the KeyValues cursor ON the team section. */
void Branding_LoadTeamFromKv(KeyValues kv, int teamIndex) {
  kv.GetString("tag", g_TeamTags[teamIndex], sizeof(g_TeamTags[]), "");
  kv.GetString("logo", g_TeamLogos[teamIndex], sizeof(g_TeamLogos[]), "");
  TrimString(g_TeamTags[teamIndex]);
  TrimString(g_TeamLogos[teamIndex]);
}

/**
 * Called from LoadMatchConfig once both team sections are loaded, while the
 * KeyValues are still open (LoadMatchConfig closes them before it sets up
 * the sides).
 */
void Branding_ReadMatchKv(KeyValues kv) {
  g_LeagueMatch = kv.GetNum("team_match", 0) != 0;
}

/** Called from LoadMatchConfig once the starting sides are set. */
void Branding_OnMatchLoaded() {
  g_TeamNamesShown = true;
  Branding_ApplySides();
  Branding_ApplyAllClanTags();
}

/**
 * The server has no match any more (the match ended, was cancelled or was
 * dropped): the team names come off the scoreboard. Called from ChangeState.
 */
void Branding_OnNoMatch() {
  if (!g_TeamNamesShown) {
    return;
  }
  g_TeamNamesShown = false;
  Branding_SetCvar("mp_teamname_1", "");
  Branding_SetCvar("mp_teamname_2", "");
}

/** Called from ResetMatchData. */
void Branding_OnMatchReset() {
  bool wasLeague = g_LeagueMatch;
  g_LeagueMatch = false;
  g_TeamTags[TEAM1][0] = '\0';
  g_TeamTags[TEAM2][0] = '\0';
  g_TeamLogos[TEAM1][0] = '\0';
  g_TeamLogos[TEAM2][0] = '\0';
  Branding_OnNoMatch();
  if (wasLeague) {
    Branding_SetCvar("mp_teamname_1", "");
    Branding_SetCvar("mp_teamname_2", "");
    Branding_SetCvar("mp_teamlogo_1", "");
    Branding_SetCvar("mp_teamlogo_2", "");
    Branding_SetCvar("mp_teammatchstat_1", "");
    Branding_SetCvar("mp_teammatchstat_2", "");
    for (int i = 1; i <= MaxClients; i++) {
      if (IsClientInGame(i) && !IsFakeClient(i)) {
        CS_SetClientClanTag(i, "");
      }
    }
  }
}

/**
 * True when the engine reads the team cvars the other way round for the half
 * being played (or about to be, at a half boundary): the second half of
 * regulation and the second half of every even-numbered overtime - worked out
 * from the rounds played exactly as AreTeamsPlayingSwitchedSides does.
 */
static bool Branding_EngineReadsSwitched() {
  int played = CS_GetTeamScore(CS_TEAM_T) + CS_GetTeamScore(CS_TEAM_CT);
  int regulation = GetRegulationMaxRounds();
  if (played < regulation) {
    return played >= GetRegulationHalfLength();
  }
  int otLength = GetOvertimeRoundsPerPeriod();
  if (otLength <= 0) {
    return false;
  }
  int otRounds = played - regulation;
  int period = otRounds / otLength + 1;
  bool secondHalf = (otRounds % otLength) >= otLength / 2;
  return secondHalf && (period % 2 == 0);
}

/**
 * Puts each team's name/logo on the cvar slot the engine will show on the
 * side that team is CURRENTLY on (see the note at the top). Called after the
 * config loads, after the knife-round decision, from SwapTeamSides
 * (halftime, overtime halves), at every phase announcement (overtime starts
 * change which slot is which without a side swap) and at every live round
 * start. Cvars are only written when they change.
 */
void Branding_ApplySides() {
  if (!g_TeamNamesShown) {
    return;
  }
  char matchStat[64];
  g_LeagueMatchStatCvar.GetString(matchStat, sizeof(matchStat));
  if (!g_LeagueMatch) {
    matchStat[0] = '\0';  // the line under the name is League's
  }
  bool switched = Branding_EngineReadsSwitched();
  for (int team = TEAM1; team <= TEAM2; team++) {
    bool onCt = (g_TeamSide[team] == CS_TEAM_CT);
    // Unswitched half: CT shows slot 1. Switched half: CT shows slot 2.
    int slot = (onCt != switched) ? BRANDING_CT_SLOT : BRANDING_T_SLOT;
    char cvar[32];
    Format(cvar, sizeof(cvar), "mp_teamname_%d", slot);
    char shown[BRANDING_SCOREBOARD_NAME_BYTES + 1];
    Branding_ScoreboardName(g_TeamNames[team], shown, sizeof(shown));
    Branding_SetCvar(cvar, shown);
    Format(cvar, sizeof(cvar), "mp_teamlogo_%d", slot);
    Branding_SetCvar(cvar, g_TeamLogos[team]);
    Format(cvar, sizeof(cvar), "mp_teammatchstat_%d", slot);
    Branding_SetCvar(cvar, matchStat);
  }
}

/**
 * The clan tag a player must wear in this league match: their team's tag
 * from the launcher, or no tag for anyone not on either team. False when no
 * tag is forced on this player (not a league match, a bot, not in game).
 */
bool Branding_WantedClanTag(int client, char[] tag, int maxlen) {
  if (!g_LeagueMatch || !IsClientInGame(client) || IsFakeClient(client)) {
    return false;
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return false;
  }
  ContTeam team = GetAuthMatchTeam(auth);
  if (team == ContTeam_1 || team == ContTeam_2) {
    strcopy(tag, maxlen, g_TeamTags[view_as<int>(team)]);
  } else {
    tag[0] = '\0';
  }
  return true;
}

/** Puts the player's team tag back if it is not the one they are wearing. */
void Branding_ApplyClanTag(int client) {
  char wanted[BRANDING_TAG_LENGTH];
  if (!Branding_WantedClanTag(client, wanted, sizeof(wanted))) {
    return;
  }
  char current[64];
  CS_GetClientClanTag(client, current, sizeof(current));
  if (!StrEqual(current, wanted)) {
    CS_SetClientClanTag(client, wanted);
  }
}

/**
 * A player's settings changed (this is how the game hears about a new clan
 * tag). The game applies their own tag after this call, so the team tag goes
 * back on now, on the next frame and once more a moment later.
 */
void Branding_OnClientSettingsChanged(int client) {
  Branding_ApplyClanTag(client);
  if (!g_LeagueMatch || !IsClientInGame(client) || IsFakeClient(client)) {
    return;
  }
  int userid = GetClientUserId(client);
  RequestFrame(Frame_Branding_ReapplyClanTag, userid);
  CreateTimer(0.3, Timer_Branding_ReapplyClanTag, userid, TIMER_FLAG_NO_MAPCHANGE);
}

void Frame_Branding_ReapplyClanTag(int userid) {
  int client = GetClientOfUserId(userid);
  if (client != 0) {
    Branding_ApplyClanTag(client);
  }
}

public Action Timer_Branding_ReapplyClanTag(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client != 0) {
    Branding_ApplyClanTag(client);
  }
  return Plugin_Stop;
}

/** Once a second: nobody in a league match keeps a tag that is not their team's. */
public Action Timer_Branding_LockClanTags(Handle timer) {
  if (g_LeagueMatch) {
    Branding_ApplyAllClanTags();
  }
  return Plugin_Continue;
}

void Branding_ApplyAllClanTags() {
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientInGame(i)) {
      Branding_ApplyClanTag(i);
    }
  }
}

/**
 * A team name as it can safely go on the scoreboard: control characters,
 * quotes, semicolons, backslashes and braces left out, spaces at the ends
 * trimmed, and cut to 31 bytes without splitting a character in half.
 */
static void Branding_ScoreboardName(const char[] name, char[] out, int maxlen) {
  char kept[128];
  int length = 0;
  for (int i = 0; name[i] != '\0' && length < sizeof(kept) - 1; i++) {
    int c = name[i] & 0xFF;
    if (c < 0x20 || c == 0x7F || c == '"' || c == ';' || c == '\\' || c == '{' || c == '}') {
      continue;
    }
    kept[length++] = name[i];
  }
  kept[length] = '\0';
  if (length > BRANDING_SCOREBOARD_NAME_BYTES) {
    length = BRANDING_SCOREBOARD_NAME_BYTES;
    // The first byte left out continues a character that started inside the
    // kept part: step back so that character is left out whole.
    while (length > 0 && (kept[length] & 0xC0) == 0x80) {
      length--;
    }
    kept[length] = '\0';
  }
  TrimString(kept);
  strcopy(out, maxlen, kept);
}

static void Branding_SetCvar(const char[] name, const char[] value) {
  ConVar cvar = FindConVar(name);
  if (cvar == null) {
    return;
  }
  char current[128];
  cvar.GetString(current, sizeof(current));
  if (!StrEqual(current, value)) {
    cvar.SetString(value);
  }
}
