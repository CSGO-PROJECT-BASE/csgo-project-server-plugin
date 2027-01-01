/**
 * =============================================================================
 * CS:GO Project — teamharm.sp
 *
 * Team kill and team damage limit (added 26 September 2026).
 *
 * During a live match, every team kill and every point of damage a player does
 * to their own team is added up for the whole match (all maps of a series).
 * When a player reaches either limit:
 *   - csgop_teamkill_limit team kills (default 4), or
 *   - csgop_teamdamage_limit team damage (default 500, overkill clamped the
 *     same way as the damage report),
 * this module:
 *   1. Removes them from the match. The kick message never says why, and no
 *      chat message is sent to anybody, so nobody learns where the limit is.
 *   3. Sends the event "player_auto_report" to the host, which files it as a
 *      trolling report from the server in the launcher's Reports tab. A copy
 *      goes into logs/csgo_project_reports.log as well.
 *
 * Not counted: warmup, the knife round, damage to yourself, damage done by
 * bots, and anybody who is not on the match roster (moderators, spectators).
 * Either limit is turned off by setting it to 0.
 *
 * A moderator can let a removed player back in with csgop_unban /
 * !unbanplayer, the same command that lifts an abandon ban.
 * =============================================================================
 */

#define TEAMHARM_KICK_MESSAGE "You have been removed from this match."
#define TEAMHARM_REJOIN_MESSAGE "You cannot rejoin this match."

ConVar g_TeamKillLimitCvar;
ConVar g_TeamDamageLimitCvar;
StringMap g_TeamHarmKills;      // SteamID64 -> team kills this match.
StringMap g_TeamHarmDamage;     // SteamID64 -> team damage this match.
ArrayList g_TeamHarmRemoved;    // SteamID64s removed by this module this match.

void TeamHarm_OnPluginStart() {
  g_TeamKillLimitCvar = CreateConVar("csgop_teamkill_limit", "4",
      "Team kills in one match that get a player removed and automatically reported for trolling. "
      ... "0 turns this limit off.", 0, true, 0.0);
  g_TeamDamageLimitCvar = CreateConVar("csgop_teamdamage_limit", "500",
      "Team damage in one match that gets a player removed and automatically reported for trolling. "
      ... "0 turns this limit off.", 0, true, 0.0);
  g_TeamHarmKills = new StringMap();
  g_TeamHarmDamage = new StringMap();
  g_TeamHarmRemoved = new ArrayList(ByteCountToCells(AUTH_LENGTH));
}

/**
 * Clears every count and removal. Called with the abandon reset, which runs
 * on a new match load or a match reset but not between the maps of a series.
 */
void TeamHarm_Reset() {
  if (g_TeamHarmKills != null) {
    g_TeamHarmKills.Clear();
  }
  if (g_TeamHarmDamage != null) {
    g_TeamHarmDamage.Clear();
  }
  if (g_TeamHarmRemoved != null) {
    g_TeamHarmRemoved.Clear();
  }
}

bool TeamHarm_WasRemoved(const char[] auth) {
  return g_TeamHarmRemoved != null && g_TeamHarmRemoved.FindString(auth) != -1;
}

/**
 * A moderator let this player back in: forget the removal and start their
 * counts again from zero, so the next team hit does not remove them again.
 */
void TeamHarm_Forget(const char[] auth) {
  if (g_TeamHarmRemoved == null) {
    return;
  }
  int index = g_TeamHarmRemoved.FindString(auth);
  if (index != -1) {
    g_TeamHarmRemoved.Erase(index);
  }
  g_TeamHarmKills.Remove(auth);
  g_TeamHarmDamage.Remove(auth);
}

/**
 * True, with the attacker's SteamID64 in auth, when this hit counts: a live
 * match, a human roster player hitting somebody else on their own side.
 */
static bool TeamHarm_CountsAgainst(int attacker, int victim, char[] auth, int maxlen) {
  // 7 Oct 2026: g_GameState == ContState_Live, not IsMatchLive(). The second
  // is also true during the restarts just before LIVE, so team kills made
  // while everybody was waiting for the match to start counted towards the
  // limit that removes a player and reports them.
  if (g_GameState != ContState_Live || g_TeamHarmRemoved == null) {
    return false;
  }
  if (attacker <= 0 || victim <= 0 || attacker == victim) {
    return false;
  }
  if (!IsValidClient(attacker) || !IsValidClient(victim) || IsFakeClient(attacker)) {
    return false;
  }
  int side = GetClientTeam(attacker);
  if ((side != CS_TEAM_CT && side != CS_TEAM_T) || side != GetClientTeam(victim)) {
    return false;
  }
  if (!GetAuth(attacker, auth, maxlen)) {
    return false;
  }
  if (GetAuthRosterTeam(auth) == ContTeam_None || TeamHarm_WasRemoved(auth)) {
    return false;
  }
  return true;
}

/**
 * Called from Event_PlayerHurt (damagereport.sp) with the clamped damage.
 */
void TeamHarm_OnDamage(int attacker, int victim, int damage) {
  if (damage <= 0) {
    return;
  }
  char auth[AUTH_LENGTH];
  if (!TeamHarm_CountsAgainst(attacker, victim, auth, sizeof(auth))) {
    return;
  }
  int total = 0;
  g_TeamHarmDamage.GetValue(auth, total);
  g_TeamHarmDamage.SetValue(auth, total + damage);
  TeamHarm_CheckLimits(attacker, auth);
}

/**
 * Called from Event_PlayerDeath (live.sp).
 */
void TeamHarm_OnKill(int attacker, int victim) {
  char auth[AUTH_LENGTH];
  if (!TeamHarm_CountsAgainst(attacker, victim, auth, sizeof(auth))) {
    return;
  }
  int total = 0;
  g_TeamHarmKills.GetValue(auth, total);
  g_TeamHarmKills.SetValue(auth, total + 1);
  TeamHarm_CheckLimits(attacker, auth);
}

static void TeamHarm_CheckLimits(int client, const char[] auth) {
  int kills = 0, damage = 0;
  g_TeamHarmKills.GetValue(auth, kills);
  g_TeamHarmDamage.GetValue(auth, damage);
  int killLimit = g_TeamKillLimitCvar.IntValue;
  int damageLimit = g_TeamDamageLimitCvar.IntValue;
  bool killsHit = killLimit > 0 && kills >= killLimit;
  bool damageHit = damageLimit > 0 && damage >= damageLimit;
  if (killsHit || damageHit) {
    TeamHarm_RemovePlayer(client, auth, kills, damage, killsHit, damageHit);
  }
}

static void TeamHarm_RemovePlayer(int client, const char[] auth, int kills, int damage,
                                  bool killsHit, bool damageHit) {
  g_TeamHarmRemoved.PushString(auth);
  // On the abandon ban list too: keeps them out on reconnect, marks them as
  // abandoned in the match record, and stops the abandon countdown and its
  // team messages for them. Added BEFORE the kick, because the disconnect
  // handler checks this list to decide whether to announce anything.
  if (!IsAuthBanned(auth)) {
    g_BannedAuths.PushString(auth);
  }

  char name[MAX_NAME_LENGTH];
  GetClientName(client, name, sizeof(name));
  ContTeam team = GetAuthRosterTeam(auth);
  int round = GameRules_GetProp("m_totalRoundsPlayed") + 1;

  char limitHit[16];
  if (killsHit && damageHit) {
    strcopy(limitHit, sizeof(limitHit), "both");
  } else if (killsHit) {
    strcopy(limitHit, sizeof(limitHit), "team_kills");
  } else {
    strcopy(limitHit, sizeof(limitHit), "team_damage");
  }

  // Local audit copy, next to the player reports.
  char logPath[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, logPath, sizeof(logPath), REPORTS_LOG_FILE);
  File log = OpenFile(logPath, "a");
  if (log != null) {
    char timeStamp[64];
    FormatTime(timeStamp, sizeof(timeStamp), "%Y-%m-%d %H:%M:%S", GetTime());
    log.WriteLine("[%s] match=%s AUTOMATIC trolling report: %s(%s) removed, team kills %d, team damage %d, "
                  ... "limits %d kills or %d damage, map %d round %d",
                  timeStamp, g_MatchID, name, auth, kills, damage,
                  g_TeamKillLimitCvar.IntValue, g_TeamDamageLimitCvar.IntValue, g_MapNumber + 1, round);
    delete log;
  }
  LogMessage("[CS:GO Project] %s (%s) removed for team harm: %d team kills, %d team damage.",
             name, auth, kills, damage);

  char escName[MAX_NAME_LENGTH * 2];
  JsonEscape(name, escName, sizeof(escName));
  char details[512];
  Format(details, sizeof(details),
         "\"reason\": \"trolling\", \"limit_hit\": \"%s\", "
         ... "\"reported\": {\"steamid64\": \"%s\", \"name\": \"%s\", \"team\": \"team%d\"}, "
         ... "\"team_kills\": %d, \"team_damage\": %d, \"kill_limit\": %d, \"damage_limit\": %d, "
         ... "\"map_number\": %d, \"round\": %d",
         limitHit, auth, escName, view_as<int>(team) + 1, kills, damage,
         g_TeamKillLimitCvar.IntValue, g_TeamDamageLimitCvar.IntValue, g_MapNumber, round);
  SendRemoteEvent("player_auto_report", details);

  // Kicked a moment later rather than from inside the damage or death event.
  CreateTimer(0.1, Timer_TeamHarmKick, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_TeamHarmKick(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client > 0 && IsClientConnected(client)) {
    KickClient(client, "%s", TEAMHARM_KICK_MESSAGE);
  }
  return Plugin_Stop;
}
