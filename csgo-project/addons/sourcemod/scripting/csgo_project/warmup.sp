/**
 * =============================================================================
 * CS:GO Project — warmup.sp
 *
 * Warmup: setting it up, full money all the time, and no grenades.
 * =============================================================================
 */

/**
 * Common warmup setup: exec warmup cfg, start the 5-minute connect countdown,
 * reset ready states.
 */
void SetupWarmupStage() {
  char cfg[PLATFORM_MAX_PATH];
  GetModeWarmupCfg(cfg, sizeof(cfg));
  ExecuteMatchConfigCfg(cfg);
  ServerCommand("mp_warmup_start");
  ResetReadyStatus();
  StartConnectCountdown();
  // Instant-ready push to the matchmaking coordinator: unlocks the players'
  // CONNECT button immediately instead of waiting for its RCON status poll.
  NotifyCoordinatorServerReady();
}

// ---------------------------------------------------------------------------
// Warmup money refill (Section 6): constant max money during warmup states.
// ---------------------------------------------------------------------------
public Action Timer_WarmupMoney(Handle timer) {
  if (g_GameState != ContState_Warmup && g_GameState != ContState_PreVeto &&
      g_GameState != ContState_Veto) {
    return Plugin_Continue;
  }
  int money = g_WarmupMoneyCvar.IntValue;
  for (int i = 1; i <= MaxClients; i++) {
    // Only write when needed; an unconditional set dirties the netprop for
    // every player every second.
    if (IsValidClient(i) && !IsFakeClient(i) &&
        GetEntProp(i, Prop_Send, "m_iAccount") != money) {
      SetEntProp(i, Prop_Send, "m_iAccount", money);
    }
  }
  // No utility during warmup: remove any grenades players are holding (buying
  // them is also blocked in warmup.cfg via mp_buy_allow_grenades 0). This is
  // self-contained — it only runs in warmup states, so nothing to restore.
  StripWarmupUtility();
  return Plugin_Continue;
}

/**
 * True for every thrown-utility weapon class (HE, flash, smoke, molotov,
 * incendiary, decoy, TA/sensor grenade).
 */
bool IsGrenadeWeapon(const char[] cls) {
  return StrEqual(cls, "weapon_hegrenade") || StrEqual(cls, "weapon_flashbang") ||
         StrEqual(cls, "weapon_smokegrenade") || StrEqual(cls, "weapon_molotov") ||
         StrEqual(cls, "weapon_incgrenade") || StrEqual(cls, "weapon_decoy") ||
         StrEqual(cls, "weapon_tagrenade");
}

/**
 * Removes all grenades from every alive player. Called each second during
 * warmup states so no utility can be used in warmup (it made things messy).
 */
void StripWarmupUtility() {
  char cls[64];
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsValidClient(i) || IsFakeClient(i) || !IsPlayerAlive(i)) {
      continue;
    }
    int size = GetEntPropArraySize(i, Prop_Send, "m_hMyWeapons");
    for (int slot = 0; slot < size; slot++) {
      int weapon = GetEntPropEnt(i, Prop_Send, "m_hMyWeapons", slot);
      if (weapon == -1) {
        continue;
      }
      if (GetEntityClassname(weapon, cls, sizeof(cls)) && IsGrenadeWeapon(cls)) {
        RemovePlayerItem(i, weapon);
        AcceptEntityInput(weapon, "Kill");
      }
    }
  }
}
