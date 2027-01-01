/**
 * =============================================================================
 * Honour Duels — rounds.sp
 *
 * A round of a duel: the countdown, spawning, the freeze, kills and damage.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Rounds                                                              */
/* ------------------------------------------------------------------ */

public Action Timer_StartRound(Handle timer, int slot)
{
	StartRound(slot);
	return Plugin_Stop;
}

// Both players back at their ends, frozen, and the countdown starts.
void StartRound(int slot)
{
	if (g_iState[slot] == STATE_FREE || g_iState[slot] == STATE_ENDED)
	{
		return;
	}
	if (g_iClient[slot][0] == 0 || g_iClient[slot][1] == 0)
	{
		g_iState[slot] = STATE_WAITING;
		return;
	}
	g_iState[slot] = STATE_COUNTDOWN;
	g_iCount[slot] = cvCountdown.IntValue;
	g_iRound[slot]++;
	for (int side = 0; side < 2; side++)
	{
		PutAtEnd(g_iClient[slot][side]);
	}
	delete g_hCountdown[slot];
	ShowCountdown(slot);
	g_hCountdown[slot] = CreateTimer(1.0, Timer_Countdown, slot, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

// Counts down before a round.
public Action Timer_Countdown(Handle timer, int slot)
{
	if (g_iState[slot] != STATE_COUNTDOWN)
	{
		g_hCountdown[slot] = null;
		return Plugin_Stop;
	}
	g_iCount[slot]--;
	if (g_iCount[slot] > 0)
	{
		ShowCountdown(slot);
		return Plugin_Continue;
	}
	g_hCountdown[slot] = null;
	g_iState[slot] = STATE_LIVE;
	for (int side = 0; side < 2; side++)
	{
		int c = g_iClient[slot][side];
		if (c != 0 && IsClientInGame(c))
		{
			FreezePlayer(c, false);
			PrintCenterText(c, "FIGHT!");
		}
	}
	if (!g_bWentLive[slot])
	{
		g_bWentLive[slot] = true;
		LogToGame("HonourDuel live duel=%s", g_sDuelId[slot]);
	}
	return Plugin_Stop;
}

void ShowCountdown(int slot)
{
	for (int side = 0; side < 2; side++)
	{
		int c = g_iClient[slot][side];
		if (c != 0 && IsClientInGame(c))
		{
			PrintCenterText(c, "Round %d  |  You %d - %d Them  |  Live in %d", g_iRound[slot], g_iScore[slot][side],
				g_iScore[slot][1 - side], g_iCount[slot]);
		}
	}
}

public Action Timer_Respawn(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client != 0 && IsClientInGame(client) && g_iDuelOf[client] != -1)
	{
		PutAtEnd(client);
		int slot = g_iDuelOf[client];
		// On their own at the start: free to warm up, but the duel waits.
		FreezePlayer(client, g_iState[slot] == STATE_COUNTDOWN);
	}
	return Plugin_Stop;
}

// Alive, at their end of the arena, full health, armour, and the duel's weapons.
void PutAtEnd(int client)
{
	if (client == 0 || !IsClientInGame(client))
	{
		return;
	}
	int slot = g_iDuelOf[client];
	if (slot == -1)
	{
		return;
	}
	int team = g_iSideOf[client] == 0 ? TEAM_T : TEAM_CT;
	if (GetClientTeam(client) != team)
	{
		ChangeClientTeam(client, team);
	}
	if (!IsPlayerAlive(client))
	{
		CS_RespawnPlayer(client);   // Event_PlayerSpawn finishes the job
		return;
	}
	Equip(client);
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client == 0 || !IsClientInGame(client))
	{
		return;
	}
	if (g_iDuelOf[client] == -1)
	{
		// Not in a duel: nothing to do here but watch.
		if (!IsFakeClient(client) && GetClientTeam(client) > TEAM_SPEC)
		{
			CreateTimer(0.1, Timer_ToSpec, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
		}
		return;
	}
	// A frame later, so the game has finished its own spawn first.
	CreateTimer(0.1, Timer_Equip, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_ToSpec(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client != 0 && IsClientInGame(client) && g_iDuelOf[client] == -1)
	{
		ChangeClientTeam(client, TEAM_SPEC);
	}
	return Plugin_Stop;
}

public Action Timer_Equip(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client != 0 && IsClientInGame(client) && IsPlayerAlive(client) && g_iDuelOf[client] != -1)
	{
		Equip(client);
	}
	return Plugin_Stop;
}

// Frozen: cannot move or shoot, can look around.
void FreezePlayer(int client, bool frozen)
{
	if (client == 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
	{
		return;
	}
	SetEntPropFloat(client, Prop_Send, "m_flLaggedMovementValue", frozen ? 0.0 : 1.0);
	float next = frozen ? GetGameTime() + float(cvCountdown.IntValue) + 1.0 : GetGameTime();
	SetEntPropFloat(client, Prop_Send, "m_flNextAttack", next);
}

// Somebody died: gives the point and starts the next round.
public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	int attacker = GetClientOfUserId(event.GetInt("attacker"));
	if (victim == 0)
	{
		return;
	}
	int slot = g_iDuelOf[victim];
	if (slot == -1 || g_iState[slot] != STATE_LIVE)
	{
		if (slot != -1 && g_iState[slot] == STATE_WAITING)
		{
			// Died while waiting on their own (fell off, say): back to their end.
			CreateTimer(1.0, Timer_Respawn, GetClientUserId(victim), TIMER_FLAG_NO_MAPCHANGE);
		}
		return;
	}
	int side = g_iSideOf[victim];
	int scorer = 1 - side;   // a suicide or a fall still gives the round to the other one
	if (attacker != 0 && attacker != victim && g_iDuelOf[attacker] == slot)
	{
		scorer = g_iSideOf[attacker];
		g_iKills[slot][scorer]++;
		if (event.GetBool("headshot"))
		{
			g_iHeadshots[slot][scorer]++;
		}
	}
	g_iScore[slot][scorer]++;
	g_iState[slot] = STATE_COUNTDOWN;   // nothing counts until the next round
	LogToGame("HonourDuel score duel=%s a=%d b=%d ka=%d kb=%d hsa=%d hsb=%d", g_sDuelId[slot], g_iScore[slot][0], g_iScore[slot][1],
		g_iKills[slot][0], g_iKills[slot][1], g_iHeadshots[slot][0], g_iHeadshots[slot][1]);

	if (g_iScore[slot][scorer] >= g_iFirstTo[slot])
	{
		EndDuel(slot, scorer, "played");
		return;
	}
	for (int s = 0; s < 2; s++)
	{
		int c = g_iClient[slot][s];
		if (c != 0 && IsClientInGame(c))
		{
			if (s == scorer)
			{
				PrintCenterText(c, "Round won  |  You %d - %d Them", g_iScore[slot][s], g_iScore[slot][1 - s]);
			}
			else
			{
				PrintCenterText(c, "Round lost  |  You %d - %d Them", g_iScore[slot][s], g_iScore[slot][1 - s]);
			}
		}
	}
	CreateTimer(cvRespawnDelay.FloatValue, Timer_StartRound, slot, TIMER_FLAG_NO_MAPCHANGE);
}

/* ------------------------------------------------------------------ */
/* Damage: only your own opponent, and only while the round is live    */
/* ------------------------------------------------------------------ */

public Action Hook_TakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	int slot = g_iDuelOf[victim];
	if (slot == -1)
	{
		return Plugin_Continue;
	}
	if (g_iState[slot] != STATE_LIVE)
	{
		damage = 0.0;
		return Plugin_Changed;
	}
	if (attacker >= 1 && attacker <= MaxClients && attacker != victim && g_iDuelOf[attacker] != slot)
	{
		damage = 0.0;
		return Plugin_Changed;
	}
	return Plugin_Continue;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	// The game restarted the round (a restart command, say): put every duel back.
	for (int i = 0; i < MAX_DUELS; i++)
	{
		if (g_iState[i] == STATE_COUNTDOWN || g_iState[i] == STATE_LIVE)
		{
			CreateTimer(1.0, Timer_StartRound, i, TIMER_FLAG_NO_MAPCHANGE);
		}
	}
}
