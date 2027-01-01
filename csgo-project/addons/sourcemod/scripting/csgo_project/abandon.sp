/**
 * =============================================================================
 * CS:GO Project — abandon.sp
 *
 * Mid-match disconnect handling: a per-player reconnect countdown
 * (csgop_abandon_timeout, default 5 minutes) that becomes active once the live
 * match config is loaded (going live) and stays active for the rest of the
 * match whenever a roster player is NOT in the game.
 *
 * Key rules (per spec):
 *  - The countdown is CUMULATIVE per player and never resets on rejoin. It only
 *    pauses while the player is connected and resumes (from where it left off)
 *    while they are absent.
 *  - It is active at all times a roster player is out of the game after the live
 *    config is loaded, including across the maps of a series.
 *  - The team that lost the player is reminded every 30 seconds, then every 15
 *    seconds during the final minute.
 *  - When it expires the player is banned from the server for the rest of the
 *    match (they cannot reconnect — see OnClientPostAdminCheck), maximum Elo
 *    loss is flagged to the backend, and BOTH teams are notified.
 *
 * State lives in the main file: g_BannedAuths (ArrayList of SteamID64),
 * g_AbandonSecondsLeft (SteamID64 -> seconds left), g_AbandonTimer.
 * =============================================================================
 */

/**
 * Starts (or resumes) the 1-second abandon tick. Called when the match goes
 * live, and again at the start of each subsequent map of a series (the timer is
 * torn down in OnMapEnd but the per-player seconds are retained).
 */
void StartAbandonTracking() {
  if (g_AbandonTimer == null) {
    g_AbandonTimer = CreateTimer(1.0, Timer_AbandonTick, _, TIMER_REPEAT);
  }
}

void StopAbandonTracking() {
  DeleteTimerSafe(g_AbandonTimer);
}

/**
 * Full reset of the abandon/ban state. Called on new-match load / match reset
 * only — NOT between the maps of a series, where the countdown must persist.
 */
void ResetAbandonState() {
  StopAbandonTracking();
  if (g_AbandonSecondsLeft != null) {
    g_AbandonSecondsLeft.Clear();
  }
  if (g_BannedAuths != null) {
    g_BannedAuths.Clear();
  }
  TeamHarm_Reset();
  Afk_Reset();
  LastRound_Reset();
}

bool IsAuthBanned(const char[] auth) {
  return g_BannedAuths != null && g_BannedAuths.FindString(auth) != -1;
}

/**
 * Seconds left before this player is banned. Defaults to the full timeout until
 * they first go absent (their remaining seconds are only stored once counting
 * down begins).
 */
int GetAbandonSecondsLeft(const char[] auth) {
  int left;
  if (g_AbandonSecondsLeft != null && g_AbandonSecondsLeft.GetValue(auth, left)) {
    return left;
  }
  return g_AbandonTimeoutCvar.IntValue;
}

/**
 * Last known name for a SteamID64 (falls back to a generic label).
 */
void GetAuthName(const char[] auth, char[] buffer, int maxlen) {
  if (!g_PlayerNames.GetString(auth, buffer, maxlen) || strlen(buffer) == 0) {
    strcopy(buffer, maxlen, "A player");
  }
}

/**
 * Which match team a roster SteamID64 belongs to (team1/team2 only).
 */
ContTeam GetAuthRosterTeam(const char[] auth) {
  if (g_TeamAuths[TEAM1].FindString(auth) != -1) {
    return ContTeam_1;
  }
  if (g_TeamAuths[TEAM2].FindString(auth) != -1) {
    return ContTeam_2;
  }
  return ContTeam_None;
}

/**
 * =============================================================================
 * Undoing an abandon ban
 * =============================================================================
 *
 * The abandon ban is the only thing in this plugin that actually bans anybody,
 * and it is the one most likely to catch somebody who did nothing wrong. A
 * power cut, a crash, a router rebooting, an ISP dropping them for ninety
 * seconds - from in here all of those look exactly like walking out of a match
 * that was going badly, because the only thing the plugin can see is that
 * somebody is not there.
 *
 * Undoing it properly means undoing THREE things, and letting them back in is
 * only the first. The other two are invisible from the server, which is why
 * this is a command rather than something a moderator does by hand.
 *
 *   1. The ban itself. They are on g_BannedAuths, so OnClientPostAdminCheck
 *      kicks them the moment they reconnect.
 *
 *   2. The maximum Elo loss. BuildPlayerStatsJson reports "abandoned" as
 *      whatever IsAuthBanned says at the moment the map ends, so taking them
 *      off the list also takes the penalty out of the map and series payloads.
 *      This is the part that would otherwise be missed: a moderator who let
 *      them back in by hand would watch them play the rest of the match and
 *      then lose their rating anyway, days later, with nothing to connect the
 *      two.
 *
 *   3. The event already sent. BanAbandoner posts player_abandoned with
 *      max_loss true the moment it happens, so the backend may have acted on
 *      it already. A matching player_unabandoned goes out here.
 *
 * And one thing that has to be put back rather than undone: the countdown.
 * BanAbandoner deletes their remaining seconds, and the clock is cumulative
 * and never resets on rejoin - so an unbanned player who is still offline
 * would be re-banned by the very next tick, one second later. They get the
 * full timeout again, which is the only fair reading of "it was not their
 * fault": whatever happened, they start from where they started.
 */
void UnbanAbandoner(const char[] auth, const char[] byWhom) {
  int index = g_BannedAuths.FindString(auth);
  if (index != -1) {
    g_BannedAuths.Erase(index);
  }
  // Also lets back in a player removed for team kills / team damage.
  TeamHarm_Forget(auth);

  /* The clock, explicitly rather than by relying on a missing key reading as
   * a full timeout. Both give the same number today; only one of them says
   * so on purpose. */
  if (g_AbandonSecondsLeft != null) {
    g_AbandonSecondsLeft.SetValue(auth, g_AbandonTimeoutCvar.IntValue);
  }

  char name[MAX_NAME_LENGTH];
  GetAuthName(auth, name, sizeof(name));

  Csgop_MessageToAll(
      "{GREEN}%s{NORMAL} has been unbanned by a moderator. The abandon penalty has been cancelled and their Elo loss reversed.",
      name);

  /* Tell the backend, in the same shape as the ban that it answers. A
   * backend that never learned about the ban can ignore this; one that did
   * needs it, because nothing else will ever contradict what it was told. */
  char escName[MAX_NAME_LENGTH * 2];
  JsonEscape(name, escName, sizeof(escName));
  char escBy[64];
  JsonEscape(byWhom, escBy, sizeof(escBy));
  char details[320];
  Format(details, sizeof(details),
         "\"steamid64\": \"%s\", \"name\": \"%s\", \"max_loss\": false, \"reversed_by\": \"%s\"",
         auth, escName, escBy);
  SendRemoteEvent("player_unabandoned", details);

  LogMessage("[CS:GO Project] %s unbanned %s (%s): abandon ban lifted, max Elo loss cancelled.",
             byWhom, name, auth);
}

/**
 * csgop_unban <steamid64|name>, and !unbanplayer in chat.
 *
 * With no argument it lists who is currently banned, because the usual case
 * is a moderator who has just been told "I got kicked" and does not have the
 * SteamID to hand.
 *
 * Not called !unban: !ban already belongs to the map veto in this plugin, and
 * sm_unban already belongs to SourceMod's own ban list. Three different
 * things called some variant of ban is how somebody eventually undoes the
 * wrong one.
 */
public Action Command_UnbanPlayer(int client, int args) {
  if (g_BannedAuths == null || g_BannedAuths.Length == 0) {
    ReplyToCommand(client, "[CS:GO Project] Nobody is banned from this match.");
    return Plugin_Handled;
  }

  if (args < 1) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_unban <steamid64|name>. Currently banned:");
    for (int i = 0; i < g_BannedAuths.Length; i++) {
      char auth[AUTH_LENGTH], name[MAX_NAME_LENGTH];
      g_BannedAuths.GetString(i, auth, sizeof(auth));
      GetAuthName(auth, name, sizeof(name));
      ReplyToCommand(client, "  %s  %s", auth, name);
    }
    return Plugin_Handled;
  }

  char arg[MAX_NAME_LENGTH];
  GetCmdArg(1, arg, sizeof(arg));

  /* A SteamID64 first, because a banned player is by definition not
   * connected and a name lookup would usually fail. */
  char match[AUTH_LENGTH] = "";

  if (g_BannedAuths.FindString(arg) != -1) {
    strcopy(match, sizeof(match), arg);
  } else {
    /* Otherwise the last known name of each banned player, matched loosely
     * so a moderator can type the part they remember. Refused when it is
     * ambiguous rather than guessing which of two people to forgive. */
    int hits = 0;
    for (int i = 0; i < g_BannedAuths.Length; i++) {
      char auth[AUTH_LENGTH], name[MAX_NAME_LENGTH];
      g_BannedAuths.GetString(i, auth, sizeof(auth));
      GetAuthName(auth, name, sizeof(name));

      if (StrContains(name, arg, false) != -1) {
        hits++;
        strcopy(match, sizeof(match), auth);
      }
    }

    if (hits > 1) {
      ReplyToCommand(client, "[CS:GO Project] \"%s\" matches %d banned players. Use the SteamID64 - run csgop_unban with no argument to list them.", arg, hits);
      return Plugin_Handled;
    }
  }

  if (match[0] == '\0') {
    ReplyToCommand(client, "[CS:GO Project] No banned player matches \"%s\". Run csgop_unban with no argument to list them.", arg);
    return Plugin_Handled;
  }

  char byWhom[64];
  if (client > 0 && IsClientInGame(client)) {
    Format(byWhom, sizeof(byWhom), "%N", client);
  } else {
    strcopy(byWhom, sizeof(byWhom), "console");
  }

  UnbanAbandoner(match, byWhom);

  char name[MAX_NAME_LENGTH];
  GetAuthName(match, name, sizeof(name));
  ReplyToCommand(client, "[CS:GO Project] %s (%s) unbanned. They can reconnect now, their countdown is back to full, and the maximum Elo loss will not be reported.",
                 name, match);

  return Plugin_Handled;
}

/**
 * One-second tick. Only runs while the live match config is loaded (going live
 * / live / pending restore). Between maps (warmup) the timer is stopped by
 * OnMapEnd and the remaining seconds are retained until the next map goes live.
 */
public Action Timer_AbandonTick(Handle timer) {
  if (!IsMatchLive()) {
    g_AbandonTimer = null;
    return Plugin_Stop;
  }

  // When each team was first seen with nobody here at all (7 Oct 2026), for
  // AwardForfeitIfOtherTeamGone in emptymatch.sp.
  int nowTime = GetTime();
  for (int t = TEAM1; t <= TEAM2; t++) {
    if (CountTeamHumans(view_as<ContTeam>(t)) > 0) {
      g_TeamEmptySince[t] = 0;
    } else if (g_TeamEmptySince[t] == 0) {
      g_TeamEmptySince[t] = nowTime;
    }
  }

  int timeout = g_AbandonTimeoutCvar.IntValue;
  for (int t = TEAM1; t <= TEAM2; t++) {
    int count = g_TeamAuths[t].Length;
    for (int i = 0; i < count; i++) {
      char auth[AUTH_LENGTH];
      g_TeamAuths[t].GetString(i, auth, sizeof(auth));

      if (IsAuthBanned(auth)) {
        continue;  // Already banned.
      }
      if (IsRosterAuthConnected(auth)) {
        continue;  // Present -> clock paused (and never reset).
      }

      int left = GetAbandonSecondsLeft(auth);
      // Clamp to the current timeout so a lowered cvar mid-match still behaves.
      if (left > timeout) {
        left = timeout;
      }
      left--;

      if (left <= 0) {
        g_AbandonSecondsLeft.Remove(auth);
        BanAbandoner(auth, view_as<ContTeam>(t));
      } else {
        g_AbandonSecondsLeft.SetValue(auth, left);
        MaybeAnnounceAbandon(auth, view_as<ContTeam>(t), left);
      }
    }
  }
  return Plugin_Continue;
}

/**
 * Reminder cadence, shown only to the team that lost the player: every 30
 * seconds normally, then every 15 seconds during the final minute.
 */
void MaybeAnnounceAbandon(const char[] auth, ContTeam team, int left) {
  bool announce;
  if (left <= 60) {
    announce = (left % 15 == 0);
  } else {
    announce = (left % 30 == 0);
  }
  if (!announce) {
    return;
  }
  char name[MAX_NAME_LENGTH];
  GetAuthName(auth, name, sizeof(name));
  char timeStr[16];
  FormatTimeString(left, timeStr, sizeof(timeStr));
  Csgop_MessageToTeam(team,
      "{LIGHT_RED}%s{NORMAL} has {GREEN}%s{NORMAL} to reconnect before being {LIGHT_RED}banned{NORMAL} (max Elo loss).",
      name, timeStr);
}

/**
 * Immediate warning the moment a roster player disconnects mid-match. The 1s
 * tick then takes over the cadence. Non-team players (spectators/moderators)
 * have no abandon clock.
 */
void NotifyAbandonStartedIfRoster(int client) {
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return;
  }
  ContTeam team = GetAuthRosterTeam(auth);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return;
  }
  if (IsAuthBanned(auth)) {
    return;
  }
  // Keep the name fresh for the later team reminders / ban message (the
  // launcher username, never the forced "name | rank" tag).
  Names_TrackClient(client, auth);
  char name[MAX_NAME_LENGTH];
  GetAuthName(auth, name, sizeof(name));

  int left = GetAbandonSecondsLeft(auth);
  char timeStr[16];
  FormatTimeString(left, timeStr, sizeof(timeStr));
  Csgop_MessageToTeam(team,
      "{LIGHT_RED}%s{NORMAL} disconnected — {GREEN}%s{NORMAL} to reconnect before being {LIGHT_RED}banned{NORMAL} (max Elo loss).",
      name, timeStr);

  // Defensive: normally started at going live, but ensure the tick is running.
  StartAbandonTracking();
}

/**
 * Bans an abandoner for the remainder of the match, flags maximum Elo loss to
 * the backend, and notifies both teams.
 */
void BanAbandoner(const char[] auth, ContTeam team) {
  if (!IsAuthBanned(auth)) {
    g_BannedAuths.PushString(auth);
  }
  char name[MAX_NAME_LENGTH];
  GetAuthName(auth, name, sizeof(name));
  int teamIndex = view_as<int>(team);

  Csgop_MessageToAll(
      "{LIGHT_RED}%s{NORMAL} (%s) failed to reconnect in time and is {LIGHT_RED}BANNED{NORMAL} from this match. Maximum Elo loss applied.",
      name, g_TeamNames[teamIndex]);

  // Real-time max-loss signal to the backend. The per-map / series Elo payloads
  // also carry "abandoned": true for this SteamID64 (see BuildPlayerStatsJson),
  // so the rating service can apply the maximum loss when it processes the map.
  char escName[MAX_NAME_LENGTH * 2];
  JsonEscape(name, escName, sizeof(escName));
  char details[256];
  Format(details, sizeof(details),
         "\"steamid64\": \"%s\", \"name\": \"%s\", \"team\": \"team%d\", \"max_loss\": true",
         auth, escName, teamIndex + 1);
  SendRemoteEvent("player_abandoned", details);

  // If they happen to be connected at this instant, remove them now; the ban
  // check in OnClientPostAdminCheck keeps them out on any reconnect attempt.
  int client = FindClientByAuth(auth);
  if (client != -1) {
    KickClient(client, "[CS:GO Project] Banned for abandoning the match.");
  }
}
