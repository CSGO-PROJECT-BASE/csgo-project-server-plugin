/**
 * =============================================================================
 * CS:GO Project — coachview.sp (22 Dec 2026)
 *
 * Coaches see only their own team, in first person (the owner, 22 Dec 2026:
 * "locked to their own team pov only").
 *
 * The well known coach bugs of 2020 let a coach's camera stay free, or show
 * the other team. From the knife round (or coin flip) until the match is
 * over, a coach's camera is checked every server tick: it must be first
 * person (in-eye) on a living player of the team they coach. Anything else
 * (free camera, third person, a fixed map camera, an enemy, nobody) is put
 * straight back onto one of their own players in the same tick, so the
 * camera keys cannot show anything else. The commands that change the camera
 * mode or move it freely (spec_mode, spec_goto, spec_lerpto) are refused.
 *
 * When the whole team is dead nothing is changed: nobody on that team is
 * left to pass anything on to.
 *
 * Only coaches are touched. Moderators and match spectators keep the normal
 * spectator camera. Coaches cannot join back in mid-match (teamlock.sp).
 * Costs next to nothing when there is no coach: one look at each player
 * every quarter second. The every-tick check is hooked on coaches only.
 * =============================================================================
 */

#define COACHVIEW_OBS_IN_EYE 4

static bool g_CoachViewHooked[MAXPLAYERS + 1];
static int g_CoachViewUser[MAXPLAYERS + 1];

static char g_CoachViewBlockedCommands[][] = {
  "spec_mode", "spec_goto", "spec_lerpto"
};

void CoachView_OnPluginStart() {
  for (int i = 0; i < sizeof(g_CoachViewBlockedCommands); i++) {
    AddCommandListener(CoachView_Command, g_CoachViewBlockedCommands[i]);
  }
  CreateTimer(0.25, Timer_CoachView, _, TIMER_REPEAT);
}

/** The team (CS_TEAM_T or CS_TEAM_CT) this person is coaching, or 0. */
static int CoachView_CoachingTeam(int client) {
  if (!IsValidClient(client) || IsFakeClient(client) || !HasEntProp(client, Prop_Send, "m_iCoachingTeam")) {
    return 0;
  }
  int team = GetEntProp(client, Prop_Send, "m_iCoachingTeam");
  return (team == CS_TEAM_T || team == CS_TEAM_CT) ? team : 0;
}

static bool CoachView_IsOn() {
  return IsPostReadyMatchState();
}

public Action CoachView_Command(int client, const char[] command, int argc) {
  if (CoachView_IsOn() && CoachView_CoachingTeam(client) != 0) {
    return Plugin_Handled;
  }
  return Plugin_Continue;
}

/** Finds coaches and hooks their camera check; lets go of anyone who stopped. */
public Action Timer_CoachView(Handle timer) {
  bool on = CoachView_IsOn();
  for (int i = 1; i <= MaxClients; i++) {
    int coaching = CoachView_CoachingTeam(i);
    if (coaching != 0) {
      // Coaching the other team: back to their own, at every stage (coach.sp).
      Coach_FixSide(i, coaching);
      coaching = CoachView_CoachingTeam(i);
    }
    if (coaching != 0) {
      Coach_Remember(i);  // so a dropped coach comes back as a coach (coach.sp)
    }
    bool isCoach = on && coaching != 0;
    if (isCoach) {
      if (!g_CoachViewHooked[i] || g_CoachViewUser[i] != GetClientUserId(i)) {
        SDKHook(i, SDKHook_PostThinkPost, CoachView_PostThinkPost);
        g_CoachViewHooked[i] = true;
        g_CoachViewUser[i] = GetClientUserId(i);
      }
      CoachView_Fix(i);
    } else if (g_CoachViewHooked[i]) {
      if (IsClientInGame(i) && g_CoachViewUser[i] == GetClientUserId(i)) {
        SDKUnhook(i, SDKHook_PostThinkPost, CoachView_PostThinkPost);
      }
      g_CoachViewHooked[i] = false;
      g_CoachViewUser[i] = 0;
    }
  }
  return Plugin_Continue;
}

void CoachView_OnClientDisconnect(int client) {
  // Seen coaching as they leave: written down even if they left within a
  // quarter second of starting, so they come back as a coach (coach.sp).
  if (CoachView_CoachingTeam(client) != 0) {
    Coach_Remember(client);
  }
  // SourceMod drops a leaving player's hooks itself.
  g_CoachViewHooked[client] = false;
  g_CoachViewUser[client] = 0;
}

public void CoachView_PostThinkPost(int client) {
  if (CoachView_IsOn()) {
    CoachView_Fix(client);
  }
}

// Lets a coach see only their own team.
static void CoachView_Fix(int client) {
  int team = CoachView_CoachingTeam(client);
  if (team == 0) {
    return;
  }
  int mode = GetEntProp(client, Prop_Send, "m_iObserverMode");
  int target = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
  bool targetOk = target >= 1 && target <= MaxClients && IsClientInGame(target) &&
                  IsPlayerAlive(target) && GetClientTeam(target) == team;
  if (targetOk && mode == COACHVIEW_OBS_IN_EYE) {
    return;
  }
  if (!targetOk) {
    target = -1;
    for (int i = 1; i <= MaxClients; i++) {
      if (IsClientInGame(i) && IsPlayerAlive(i) && GetClientTeam(i) == team) {
        target = i;
        break;
      }
    }
    if (target == -1) {
      return;  // the whole team is dead
    }
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", target);
  }
  if (mode != COACHVIEW_OBS_IN_EYE) {
    SetEntProp(client, Prop_Send, "m_iObserverMode", COACHVIEW_OBS_IN_EYE);
  }
}
