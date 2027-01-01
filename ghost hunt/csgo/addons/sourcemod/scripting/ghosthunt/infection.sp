/**
 * =============================================================================
 * Ghost Hunt — infection.sp
 *
 * Deaths: a dead hunter becomes a ghost, ghosts come back after a few seconds, and
 * the round ends when no hunters are left.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Deaths and the infection                                            */
/* ------------------------------------------------------------------ */

// A hunter was caught: they become a ghost.
public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	if (!InPlay())
	{
		return;
	}
	int victim   = GetClientOfUserId(event.GetInt("userid"));
	int attacker = GetClientOfUserId(event.GetInt("attacker"));
	if (victim == 0 || g_bQuietMove[victim])
	{
		return;
	}

	RemoveGlow(victim);
	g_bHaunted[victim] = false;
	int team = GetClientTeam(victim);

	if (team == TEAM_HUNTER)
	{
		if (g_bRoundLive)
		{
			EmitSoundToClient(victim, "*" ... SND ... "turned.wav", SOUND_FROM_PLAYER, SNDCHAN_STATIC, SNDLEVEL_NONE);
			if (attacker > 0 && attacker != victim && GetClientTeam(attacker) == TEAM_GHOST)
			{
				PrintToChatAll("%s\x10%N\x01 turned \x0B%N\x01 into a ghost.", PREFIX, attacker, victim);
			}
			else
			{
				PrintToChatAll("%s\x0B%N\x01 died and came back as a ghost.", PREFIX, victim);
			}
		}
		RequestFrame(Frame_TurnIntoGhost, GetClientUserId(victim));
		ScheduleRespawn(victim);
	}
	else if (team == TEAM_GHOST)
	{
		ScheduleRespawn(victim);
	}
}

public void Frame_TurnIntoGhost(int userid)
{
	int client = GetClientOfUserId(userid);
	if (client == 0 || !IsClientInGame(client))
	{
		return;
	}
	// Join the ghosts straight away, so the wait before coming back is spent
	// watching the ghosts, not the hunters they are about to hunt. (The freeze
	// that once made this wait was the knife bug, fixed on 22 October.)
	if (!IsPlayerAlive(client) && GetClientTeam(client) == TEAM_HUNTER)
	{
		Trace("death: %N joins the ghosts now", client);
		MovePlayer(client, TEAM_GHOST, false);
	}
	CheckRoundState();
}

void ScheduleRespawn(int client)
{
	if (!g_bRoundLive)
	{
		return;
	}
	DataPack pack;
	CreateDataTimer(cvRespawn.FloatValue, Timer_Respawn, pack, TIMER_FLAG_NO_MAPCHANGE);
	pack.WriteCell(GetClientUserId(client));
	pack.WriteCell(g_iRoundSerial);
}

// Brings a caught player back as a ghost.
public Action Timer_Respawn(Handle timer, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	int serial = pack.ReadCell();
	if (client == 0 || !IsClientInGame(client) || serial != g_iRoundSerial || !g_bRoundLive)
	{
		return Plugin_Stop;
	}
	if (IsPlayerAlive(client))
	{
		return Plugin_Stop;
	}
	if (GetClientTeam(client) == TEAM_HUNTER)
	{
		Trace("respawn: %N joins the ghosts", client);
		MovePlayer(client, TEAM_GHOST, false);
	}
	if (GetClientTeam(client) == TEAM_GHOST)
	{
		Trace("respawn: %N", client);
		CS_RespawnPlayer(client);
	}
	return Plugin_Stop;
}

// Ends the round when no hunters are left, and boosts the last hunter
void CheckRoundState()
{
	if (!g_bRoundLive)
	{
		return;
	}
	if (CountPlaying() == 0)
	{
		return;
	}
	int hunters = CountAlive(TEAM_HUNTER);
	if (hunters == 0)
	{
		EndRound(TEAM_GHOST);
		return;
	}
	if (hunters == 1 && !g_bLastHunterDone && CountPlaying() > 2)
	{
		g_bLastHunterDone = true;
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsHunter(i))
			{
				SetEntityHealth(i, cvLastHunterHealth.IntValue);
				PrintToChatAll("%s\x0B%N\x01 is the \x02LAST HUNTER\x01.", PREFIX, i);
				PrintCenterText(i, "You are the LAST HUNTER. Health boosted.");
			}
		}
	}
}

public void OnClientDisconnect_Post(int client)
{
	if (g_bRoundLive)
	{
		CreateTimer(0.1, Timer_CheckRound, _, TIMER_FLAG_NO_MAPCHANGE);
	}
}

public Action Timer_CheckRound(Handle timer)
{
	CheckRoundState();
	return Plugin_Stop;
}
