/**
 * =============================================================================
 * CS:GO Project — teamlock.sp (22 Dec 2026)
 *
 * Nobody changes side once a match has started.
 *
 * Before this, a match player could type "jointeam" or "spectate" (or pick a
 * side in the team menu) in the middle of a live match: the server only
 * limited it to once a second (serverguard.sp), mp_limitteams and
 * mp_autoteambalance are 0, and the plugin only placed players when they
 * joined. A player could go to spectate, see everyone, and come back, or
 * move to the other team. A spectator or a coach could join a team.
 *
 * From the knife round (or Wingman's coin flip) until the match is over:
 *  - "jointeam", "spectate" and "coach" typed by a person are refused;
 *  - a match player who is not on a team (just back from a disconnect, or the
 *    game put them in spectate) and asks to join is put on their own side by
 *    the plugin, exactly as when they join (CheckClientTeam in whitelist.sp).
 *    Never anyone already on T or CT, so a side swap at half time or in
 *    overtime (the game moves everyone itself) is never upset, and a coach is
 *    never moved onto the team.
 * Bots (stand-ins included) are never touched. Warmup, veto, the end of the
 * match, and servers with no match loaded (deathmatch, fun modes, casual) are
 * left alone. Moves the plugin or an admin makes go through ChangeClientTeam
 * or CS_SwitchTeam, not these commands, so they still work.
 *
 * Review fixes (22 Dec 2026):
 *  - a coach who drops and comes back is put back as a coach by
 *    CheckClientTeam (coach.sp), never as a sixth player;
 *  - before the match, a coach who picks a team or spectate themselves stops
 *    being a coach;
 *  - an admin can hold a match player in spectate (csgop_holdspec <steamid>)
 *    until an admin lets them go (csgop_releasespec <steamid>). It lasts the
 *    whole match, through warm-up and reconnects, and ends when the match is
 *    cleared.
 * =============================================================================
 */

#define TEAMLOCK_NOTICE_WAIT 3.0

ConVar g_TeamLockCvar;

static float g_TeamLockNoticeAt[MAXPLAYERS + 1];
static int g_TeamLockNoticeUser[MAXPLAYERS + 1];

void TeamLock_OnPluginStart() {
  g_TeamLockCvar = CreateConVar("csgop_team_lock", "1",
      "1: during a match (knife round or coin flip until the end) nobody can switch team, go to spectate or become a coach. 0: off.",
      _, true, 0.0, true, 1.0);
  AddCommandListener(TeamLock_Command, "jointeam");
  AddCommandListener(TeamLock_Command, "spectate");
  AddCommandListener(TeamLock_Command, "coach");
  RegAdminCmd("csgop_holdspec", Command_HoldSpec, ADMFLAG_CHANGEMAP,
      "Moves a match player to spectate and keeps them there until csgop_releasespec");
  RegAdminCmd("csgop_releasespec", Command_ReleaseSpec, ADMFLAG_CHANGEMAP,
      "Lets a player held by csgop_holdspec go back to their team");
}

// ---------------------------------------------------------------------------
// Held in spectate by an admin
// ---------------------------------------------------------------------------
static StringMap g_SpecHoldAuths;

/** True if an admin is holding this person in spectate. */
bool SpecHold_IsHeld(int client) {
  if (g_SpecHoldAuths == null || g_SpecHoldAuths.Size == 0 || g_GameState == ContState_None) {
    return false;
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return false;
  }
  bool dummy;
  return g_SpecHoldAuths.GetValue(auth, dummy);
}

void SpecHold_OnMatchReset() {
  if (g_SpecHoldAuths != null) {
    g_SpecHoldAuths.Clear();
  }
}

static bool SpecHold_ReadAuth(int client, char[] steam64, int maxlen, const char[] usage) {
  if (GetCmdArgs() < 1) {
    ReplyToCommand(client, "[CS:GO Project] Usage: %s <steamid>", usage);
    return false;
  }
  char authArg[AUTH_LENGTH];
  GetCmdArg(1, authArg, sizeof(authArg));
  if (!ConvertAuthToSteam64(authArg, steam64, maxlen)) {
    ReplyToCommand(client, "[CS:GO Project] Could not read SteamID: %s", authArg);
    return false;
  }
  return true;
}

// Command from the host: keeps this player of the match in the spectators.
public Action Command_HoldSpec(int client, int args) {
  char steam64[AUTH_LENGTH];
  if (!SpecHold_ReadAuth(client, steam64, sizeof(steam64), "csgop_holdspec")) {
    return Plugin_Handled;
  }
  ContTeam team = GetAuthMatchTeam(steam64);
  if (g_GameState == ContState_None || (team != ContTeam_1 && team != ContTeam_2)) {
    ReplyToCommand(client, "[CS:GO Project] %s is not a player in this match.", steam64);
    return Plugin_Handled;
  }
  if (g_SpecHoldAuths == null) {
    g_SpecHoldAuths = new StringMap();
  }
  g_SpecHoldAuths.SetValue(steam64, true);
  int target = FindClientByAuth(steam64);
  if (target != -1) {
    if (HasEntProp(target, Prop_Send, "m_iCoachingTeam")) {
      SetEntProp(target, Prop_Send, "m_iCoachingTeam", 0);
    }
    if (GetClientTeam(target) != CS_TEAM_SPECTATOR) {
      ChangeClientTeam(target, CS_TEAM_SPECTATOR);
    }
    Csgop_Message(target, "An admin has moved you to spectate. You stay there until an admin lets you back.");
  }
  ReplyToCommand(client, "[CS:GO Project] Note: no stand-in bot comes in for a held player, so their team plays one short until csgop_releasespec.");
  LogMessage("[CS:GO Project] %L holds %s in spectate", client, steam64);
  ReplyToCommand(client, "[CS:GO Project] %s is held in spectate until csgop_releasespec.", steam64);
  return Plugin_Handled;
}

public Action Command_ReleaseSpec(int client, int args) {
  char steam64[AUTH_LENGTH];
  if (!SpecHold_ReadAuth(client, steam64, sizeof(steam64), "csgop_releasespec")) {
    return Plugin_Handled;
  }
  if (g_SpecHoldAuths == null || !g_SpecHoldAuths.Remove(steam64)) {
    ReplyToCommand(client, "[CS:GO Project] %s was not held in spectate.", steam64);
    return Plugin_Handled;
  }
  int target = FindClientByAuth(steam64);
  if (target != -1) {
    CheckClientTeam(target);  // back to their side (or coaching, if a coach)
    Csgop_Message(target, "An admin has let you back to your team.");
  }
  LogMessage("[CS:GO Project] %L releases %s from spectate", client, steam64);
  ReplyToCommand(client, "[CS:GO Project] %s may play again.", steam64);
  return Plugin_Handled;
}

/** True while sides are fixed: knife round, coin flip, going live, live, restoring a round. */
bool TeamLock_IsOn() {
  return g_TeamLockCvar != null && g_TeamLockCvar.BoolValue && IsPostReadyMatchState();
}

static bool TeamLock_IsCoaching(int client) {
  return HasEntProp(client, Prop_Send, "m_iCoachingTeam") &&
         GetEntProp(client, Prop_Send, "m_iCoachingTeam") != 0;
}

static void TeamLock_Notice(int client) {
  float now = GetEngineTime();
  int userid = GetClientUserId(client);
  if (g_TeamLockNoticeUser[client] == userid && now - g_TeamLockNoticeAt[client] < TEAMLOCK_NOTICE_WAIT) {
    return;
  }
  g_TeamLockNoticeUser[client] = userid;
  g_TeamLockNoticeAt[client] = now;
  Csgop_Message(client, "Teams are locked during the match. You cannot switch team, spectate or coach.");
}

public Action TeamLock_Command(int client, const char[] command, int argc) {
  if (!IsValidClient(client) || IsFakeClient(client) || Coach_IsPuttingBack(client)) {
    return Plugin_Continue;
  }
  // Held in spectate by an admin: no way back by themselves, warm-up included.
  if (SpecHold_IsHeld(client)) {
    Csgop_Message(client, "An admin has put you in spectate. Only an admin can let you back.");
    return Plugin_Handled;
  }
  // Review round 2: "coach ct" or "coach t" typed in the console may only
  // pick your own team's side, at every stage before the lock (the lock
  // refuses it anyway). Anyone not on a match team may not coach at all.
  if (!TeamLock_IsOn() && g_GameState != ContState_None && StrEqual(command, "coach", false)) {
    char arg[8];
    GetCmdArg(1, arg, sizeof(arg));
    int ownSide = Coach_OwnSide(client);
    if (ownSide == 0) {
      Csgop_Message(client, "Only players in this match can coach, and only their own team.");
      return Plugin_Handled;
    }
    if (!CoachRule_CommandAllowed(arg, ownSide)) {
      Csgop_Message(client, "You can only coach your own team. Type {GREEN}!coach{NORMAL} to coach it.");
      return Plugin_Handled;
    }
    return Plugin_Continue;
  }
  if (!TeamLock_IsOn()) {
    // Before the match: a coach who picks a team or spectate stops coaching.
    if (!StrEqual(command, "coach", false) && Coach_IsRemembered(client)) {
      Coach_ForgetBeforeMatch(client);
    }
    return Plugin_Continue;
  }
  int current = GetClientTeam(client);
  ContTeam team = GetClientMatchTeam(client);
  // A match player who is not on T or CT and is not coaching asks to join:
  // the plugin puts them on their own side (next frame, once this command
  // has been dropped), whatever side they asked for.
  if (StrEqual(command, "jointeam", false) && current != CS_TEAM_T && current != CS_TEAM_CT &&
      (team == ContTeam_1 || team == ContTeam_2) && !TeamLock_IsCoaching(client)) {
    RequestFrame(TeamLock_Frame_Place, GetClientUserId(client));
    return Plugin_Handled;
  }
  TeamLock_Notice(client);
  return Plugin_Handled;
}

public void TeamLock_Frame_Place(int userid) {
  int client = GetClientOfUserId(userid);
  if (client == 0 || !IsValidClient(client) || !TeamLock_IsOn()) {
    return;
  }
  int current = GetClientTeam(client);
  if (current == CS_TEAM_T || current == CS_TEAM_CT || TeamLock_IsCoaching(client)) {
    return;
  }
  CheckClientTeam(client);
}
