/**
 * =============================================================================
 * CS:GO Project — damagereport.sp
 *
 * Section 3: per-round damage tracking between every pair of players, with
 * end-of-round reporting.
 *
 *  - Chat: one line per ENEMY on the other team:
 *      [CS:GO Project] ENEMY_NAME Damage to: x in y hits |
 *      Damage from: x in y hits | HP [z/100]
 *  - Console: the same breakdown without the colours, at round end.
 *
 * Every enemy gets a line, including the ones nobody traded with. A round
 * where you did nothing to somebody is information too, and a report whose
 * length changes every round is harder to read at a glance than one that
 * always lists the same five people in the same order.
 * =============================================================================
 */

void ResetRoundDamageData() {
  for (int i = 0; i <= MAXPLAYERS; i++) {
    for (int j = 0; j <= MAXPLAYERS; j++) {
      g_DamageDone[i][j] = 0;
      g_HitsDone[i][j] = 0;
    }
    g_RoundDamageStat[i] = 0;
  }
}

/**
 * Forgets one slot's damage for the round, given and taken (7 Oct 2026).
 * Called when the player in it leaves.
 */
void ClearClientRoundDamage(int client) {
  if (client < 0 || client > MAXPLAYERS) {
    return;
  }
  for (int i = 0; i <= MAXPLAYERS; i++) {
    g_DamageDone[client][i] = 0;
    g_DamageDone[i][client] = 0;
    g_HitsDone[client][i] = 0;
    g_HitsDone[i][client] = 0;
  }
  g_RoundDamageStat[client] = 0;
}

/**
 * player_hurt hook: accumulates clamped damage (no overkill inflation) into
 * the attacker->victim matrix and into the attacker's map stats.
 */
public void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast) {
  int victim = GetClientOfUserId(event.GetInt("userid"));
  int attacker = GetClientOfUserId(event.GetInt("attacker"));
  if (victim <= 0 || attacker <= 0 || attacker == victim) {
    return;
  }
  if (!IsValidClient(victim) || !IsValidClient(attacker)) {
    return;
  }

  int damage = event.GetInt("dmg_health");
  int healthRemaining = event.GetInt("health");

  // Clamp overkill damage to the victim's actual remaining health, so a
  // 300-damage AWP shot on a 100hp player counts as 100 (get5 behavior).
  if (healthRemaining == 0 && damage > g_LastKnownHealth[victim]) {
    damage = g_LastKnownHealth[victim];
  }
  g_LastKnownHealth[victim] = healthRemaining;

  if (damage < 0) {
    damage = 0;
  }
  g_DamageDone[attacker][victim] += damage;
  g_HitsDone[attacker][victim]++;

  // Team damage limit (teamharm.sp). Does its own live-match and team checks.
  TeamHarm_OnDamage(attacker, victim, damage);

  // Only count enemy damage toward player stats. Accumulate into a flat
  // array here (player_hurt fires per bullet); flushed to the stats
  // StringMap once per round in FlushRoundDamageStats().
  // 7 Oct 2026: only once the match is really live. This used to count the
  // few seconds of restarts between warmup ending and LIVE as well.
  if (GetClientTeam(attacker) != GetClientTeam(victim) && g_GameState == ContState_Live) {
    g_RoundDamageStat[attacker] += damage;
  }
}

/**
 * Moves the per-round damage accumulators into the per-map stats StringMap.
 * Called at round end (and for a single client when they disconnect).
 */
void FlushRoundDamageStats() {
  for (int i = 1; i <= MaxClients; i++) {
    if (g_RoundDamageStat[i] > 0) {
      if (IsValidClient(i) && !IsFakeClient(i)) {
        AddPlayerStat(i, STAT_DAMAGE, g_RoundDamageStat[i]);
      }
      g_RoundDamageStat[i] = 0;
    }
  }
}

/**
 * Prints the end-of-round damage report to every player: one chat line per
 * living or dead enemy, plus the same thing in console without colours.
 *
 * Reports are staggered one client per frame: sending the full O(players^2)
 * burst of chat + console usermessages in the round-end frame (which already
 * carries engine round-end work) showed up as multi-ms sv spikes.
 */
int g_DamageReportCursor = 0;

void PrintDamageReports() {
  g_DamageReportCursor = 1;
  RequestFrame(Frame_PrintNextDamageReport);
}

public void Frame_PrintNextDamageReport(any data) {
  // A new round/state change resets the damage matrix; stop quietly.
  if (g_DamageReportCursor <= 0 || g_GameState != ContState_Live) {
    g_DamageReportCursor = 0;
    return;
  }
  int client = g_DamageReportCursor++;
  if (client > MaxClients) {
    g_DamageReportCursor = 0;
    return;
  }
  PrintDamageReportToClient(client);
  RequestFrame(Frame_PrintNextDamageReport);
}

// Shows a player the damage they did and took this round.
static void PrintDamageReportToClient(int client) {
  if (!IsValidClient(client) || IsFakeClient(client)) {
    return;
  }
  int clientSide = GetClientTeam(client);
  if (clientSide != CS_TEAM_CT && clientSide != CS_TEAM_T) {
    return;
  }

  // Console header (console output happens only at round end per spec).
  PrintToConsole(client, "%s Damage report for this round:", CSGOP_CHAT_PREFIX_PLAIN);

  for (int enemy = 1; enemy <= MaxClients; enemy++) {
    if (enemy == client || !IsValidClient(enemy)) {
      continue;
    }
    int enemySide = GetClientTeam(enemy);
    // Only enemies, never teammates (Section 3).
    if (enemySide == clientSide || (enemySide != CS_TEAM_CT && enemySide != CS_TEAM_T)) {
      continue;
    }

    int dealt = g_DamageDone[client][enemy];
    int taken = g_DamageDone[enemy][client];
    int dealtHits = g_HitsDone[client][enemy];
    int takenHits = g_HitsDone[enemy][client];

    int hp = 0;
    if (IsPlayerAlive(enemy)) {
      hp = GetClientHealth(enemy);
      if (hp > 100) {
        hp = 100;  // Displayed out of 100 per spec.
      }
      if (hp < 0) {
        hp = 0;
      }
    }

    char enemyName[MAX_NAME_LENGTH];
    GetClientName(enemy, enemyName, sizeof(enemyName));

    // HP color: red if dead, amber (orange) if 50 or below, green above 50.
    char hpColor[4] = "\x04";
    if (!IsPlayerAlive(enemy)) {
      hpColor = "\x02";
    } else if (hp <= 50) {
      hpColor = "\x10";
    }

    // Format: ENEMY Damage to: x in y hits | Damage from: x in y hits | HP [z/100]
    // Colors unchanged: name and damage red (\x02), hit counts blue (\x0C),
    // HP per hpColor, everything else white (\x01).
    PrintToChat(client,
                "%s \x02%s\x01 Damage to: \x02%d\x01 in \x0C%d\x01 hits | "
                ... "Damage from: \x02%d\x01 in \x0C%d\x01 hits | HP [%s%d\x01/100]",
                CSGOP_CHAT_PREFIX, enemyName, dealt, dealtHits, taken, takenHits, hpColor, hp);
    PrintToConsole(client,
                   "%s %s Damage to: %d in %d hits | Damage from: %d in %d hits | HP [%d/100]",
                   CSGOP_CHAT_PREFIX_PLAIN, enemyName, dealt, dealtHits, taken, takenHits, hp);
  }
}
