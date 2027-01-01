/**
 * =============================================================================
 * CS:GO Project — stalllog.sp
 *
 * Stall logger: writes down every server frame that took too long
 * (csgop_stall_log_ms) in logs/stalls.log. It is independent of the !badreg markers,
 * but badreg.sp still holds its settings, starts it, resets it at each map and
 * round, and closes its file. It is explained at the top of badreg.sp.
 * =============================================================================
 */

public void BadReg_OnStallCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue) {
  BadReg_UpdateStallThreshold();
}

void BadReg_UpdateStallThreshold() {
  float ms = g_StallLogMsCvar.FloatValue;
  s_StallThreshold = (ms > 0.0) ? ms / 1000.0 : 1.0e9;
}

/**
 * The plugin's only OnGameFrame: runs every server frame, whatever the mode.
 */
public void OnGameFrame() {
  BadReg_OnGameFrame();
}

/**
 * Called every server frame. Keep this a subtract and a compare: everything
 * else happens only on a stall.
 */
void BadReg_OnGameFrame() {
  float now = GetEngineTime();
  float delta = now - s_StallLastFrame;
  s_StallLastFrame = now;
  if (delta > s_StallThreshold) {
    BadReg_LogStall(now, delta);
  }
}

// Writes down when the server stood still for a moment.
static void BadReg_LogStall(float now, float delta) {
  if (now - delta <= 0.0) {
    return;  // first frame after map start / plugin load
  }
  int second = RoundToFloor(now);
  if (second != s_StallWindow) {
    s_StallWindow = second;
    s_StallWindowCount = 0;
  }
  if (++s_StallWindowCount > STALL_MAX_PER_SECOND) {
    s_StallDropped++;
    return;
  }
  if (s_StallFile == null) {
    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), STALL_LOG_FILE);
    s_StallFile = OpenFile(path, "a");
    if (s_StallFile == null) {
      return;
    }
  }
  // Wall clock = GetTime() at map start + engine seconds since then. The
  // frame that ran long ENDED at `now`, so it started at wall - delta.
  float elapsed = now - s_StallMapEngine;
  int whole = RoundToFloor(elapsed);
  int ms = RoundToFloor((elapsed - float(whole)) * 1000.0);
  int humans = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientInGame(i) && !IsFakeClient(i)) {
      humans++;
    }
  }
  int round = 0;
  bool warmup = false;
  bool freeze = false;
  if (GameRules_GetProp("m_bWarmupPeriod") != 0) {
    warmup = true;
  } else {
    round = GameRules_GetProp("m_totalRoundsPlayed") + 1;
    freeze = GameRules_GetProp("m_bFreezePeriod") != 0;
  }
  char map[64];
  GetCurrentMap(map, sizeof(map));
  s_StallFile.WriteLine("wall=%d.%03d	gap_ms=%.2f	tick=%d	engine=%.4f	map_unix=%d	map_engine=%.4f"
                        ... "	state=%s	phase=%s	round=%d	since_round_start_s=%.2f	since_freeze_end_s=%.2f"
                        ... "	humans=%d	map=%s	dropped_before=%d",
                        s_StallMapUnix + whole, ms, delta * 1000.0, GetGameTickCount(), now,
                        s_StallMapUnix, s_StallMapEngine,
                        g_StateNames[view_as<int>(g_GameState)],
                        warmup ? "warmup" : (freeze ? "freezetime" : (s_BadRegRoundEnded ? "round_end" : "live")),
                        round,
                        (s_StallRoundStart > 0.0) ? now - s_StallRoundStart : -1.0,
                        (s_StallFreezeEnd > 0.0) ? now - s_StallFreezeEnd : -1.0,
                        humans, map, s_StallDropped);
  s_StallFile.Flush();
  s_StallDropped = 0;
}
