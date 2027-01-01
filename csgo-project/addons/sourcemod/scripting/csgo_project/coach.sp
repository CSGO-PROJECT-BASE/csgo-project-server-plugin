/**
 * =============================================================================
 * CS:GO Project — coach.sp
 *
 * !coach: coaching your team, only before the match starts.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Coaching (!coach) — get5 parity
// ---------------------------------------------------------------------------
public Action Command_Coach(int client, int args) {
  if (g_GameState == ContState_None || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  ContTeam team = GetClientMatchTeam(client);
  if (team != ContTeam_1 && team != ContTeam_2) {
    Csgop_Message(client, "You are not on a team in this match.");
    return Plugin_Handled;
  }
  if (IsPostReadyMatchState() || g_GameState == ContState_PostGame) {
    Csgop_Message(client, "{GREEN}!coach{NORMAL} can only be used before the match starts.");
    return Plugin_Handled;
  }
  char side[16];
  CSTeamString(g_TeamSide[view_as<int>(team)], side, sizeof(side));
  // CS:GO's native coaching slot; requires sv_coaching_enabled 1 (set in the
  // warmup/live cfgs).
  char lowerSide[16];
  strcopy(lowerSide, sizeof(lowerSide), side);
  for (int i = 0; lowerSide[i] != '\0'; i++) {
    lowerSide[i] = CharToLower(lowerSide[i]);
  }
  FakeClientCommand(client, "coach %s", lowerSide);
  Coach_Remember(client);  // put back as a coach if they drop (below)
  Csgop_Message(client, "You are now coaching {GREEN}%s{NORMAL}.", g_TeamNames[view_as<int>(team)]);
  return Plugin_Handled;
}

// ---------------------------------------------------------------------------
// A coach who drops and comes back (22 Dec 2026, review fix)
//
// Before this, a coach who lost connection mid-match was put back by
// Timer_PlacePlayer / CheckClientTeam onto the playing side as a sixth
// player, and teamlock.sp then stopped them typing "coach". Now everyone seen
// coaching is written down by SteamID for the whole match, and putting them
// back (CheckClientTeam) makes them coach their own match team again.
//
// The record is the person's OWN match team, never the side they were seen
// coaching, so a side swap at half time cannot send them to the wrong team.
// It is only forgotten before the match (warm-up) when the person chooses a
// team or spectate themselves, and when the match is cleared.
// ---------------------------------------------------------------------------
#include "csgo_project/coachrule.sp"

static StringMap g_CoachAuths;
static bool g_CoachPuttingBack[MAXPLAYERS + 1];

/** True while Coach_PutBack itself sends the game's "coach" command (teamlock.sp lets it through). */
bool Coach_IsPuttingBack(int client) {
  return client > 0 && client <= MaxClients && g_CoachPuttingBack[client];
}

/** This person's own match team's side (CS_TEAM_T or CS_TEAM_CT), or 0. */
int Coach_OwnSide(int client) {
  ContTeam team = GetClientMatchTeam(client);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return 0;
  }
  return Sides_Real(view_as<int>(team));  // never the swapped record during a half-time break
}

/**
 * Review round 2 (22 Dec 2026): someone coaching a side that is not their
 * own team's (the game's own "coach ct" in warm-up lets anyone pick the
 * other team, and a coach hears the team they coach) is put back on their own
 * team's side, at every stage. Someone not on a match team stops coaching.
 * Called by coachview.sp's quarter-second check for every coach.
 */
void Coach_FixSide(int client, int coaching) {
  if (g_GameState == ContState_None || Sides_SwapPending()) {
    return;  // round 3: hands off during the half-time break; the game moves coaches itself
  }
  int what = CoachRule_Decide(coaching, Coach_OwnSide(client));
  if (what == COACHRULE_KEEP) {
    return;
  }
  if (what == COACHRULE_STOP) {
    SetEntProp(client, Prop_Send, "m_iCoachingTeam", 0);
    LogMessage("[CS:GO Project] %L is not on a match team: stopped coaching", client);
    return;
  }
  LogMessage("[CS:GO Project] %L was coaching the other team: put back on their own", client);
  Coach_PutBack(client, what);
  Csgop_Message(client, "You can only coach your own team.");
}

static bool Coach_Auth(int client, char[] auth, int maxlen) {
  return IsValidClient(client) && !IsFakeClient(client) && GetAuth(client, auth, maxlen);
}

/** Writes down a person who is coaching (or was, as they leave). */
void Coach_Remember(int client) {
  if (g_GameState == ContState_None) {
    return;
  }
  ContTeam team = GetClientMatchTeam(client);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return;
  }
  char auth[AUTH_LENGTH];
  if (!Coach_Auth(client, auth, sizeof(auth))) {
    return;
  }
  if (g_CoachAuths == null) {
    g_CoachAuths = new StringMap();
  }
  g_CoachAuths.SetValue(auth, true);
}

/** True if this person coaches in this match. */
bool Coach_IsRemembered(int client) {
  if (g_CoachAuths == null || g_CoachAuths.Size == 0) {
    return false;
  }
  char auth[AUTH_LENGTH];
  if (!Coach_Auth(client, auth, sizeof(auth))) {
    return false;
  }
  bool dummy;
  return g_CoachAuths.GetValue(auth, dummy);
}

/** Before the match only: the person chose a team or spectate, so stops being a coach. */
void Coach_ForgetBeforeMatch(int client) {
  if (IsPostReadyMatchState() || g_CoachAuths == null || g_CoachAuths.Size == 0) {
    return;
  }
  char auth[AUTH_LENGTH];
  if (Coach_Auth(client, auth, sizeof(auth))) {
    g_CoachAuths.Remove(auth);
  }
}

void Coach_OnMatchReset() {
  if (g_CoachAuths != null) {
    g_CoachAuths.Clear();
  }
}

/**
 * Puts a written-down coach back to coaching their own match team (called by
 * CheckClientTeam). In the game's warm-up the game's own "coach" command is
 * used, as !coach does. After that the game refuses it (and teamlock.sp
 * blocks it), so the person is put in spectate and given the coaching team
 * directly, the way get5 did.
 */
void Coach_PutBack(int client, int csTeam) {
  if (csTeam != CS_TEAM_T && csTeam != CS_TEAM_CT) {
    return;
  }
  if (HasEntProp(client, Prop_Send, "m_iCoachingTeam") &&
      GetEntProp(client, Prop_Send, "m_iCoachingTeam") == csTeam) {
    return;  // already coaching the right side
  }
  if (!IsPostReadyMatchState() && GameRules_GetProp("m_bWarmupPeriod") != 0) {
    g_CoachPuttingBack[client] = true;
    FakeClientCommand(client, "coach %s", csTeam == CS_TEAM_T ? "t" : "ct");
    g_CoachPuttingBack[client] = false;
    if (!HasEntProp(client, Prop_Send, "m_iCoachingTeam") ||
        GetEntProp(client, Prop_Send, "m_iCoachingTeam") == csTeam) {
      return;
    }
    // The game did not take it (for example already coaching the other
    // side): set it directly below, as after warm-up.
  }
  if (GetClientTeam(client) != CS_TEAM_SPECTATOR) {
    ChangeClientTeam(client, CS_TEAM_SPECTATOR);
  }
  if (HasEntProp(client, Prop_Send, "m_iCoachingTeam")) {
    SetEntProp(client, Prop_Send, "m_iCoachingTeam", csTeam);
  }
}
