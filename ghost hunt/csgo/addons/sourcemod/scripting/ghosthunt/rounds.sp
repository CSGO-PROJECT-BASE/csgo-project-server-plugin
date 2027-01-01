/**
 * =============================================================================
 * Ghost Hunt — rounds.sp
 *
 * Round flow: the start, the freeze time, the end of a round, the score and the
 * end of the match.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Round flow                                                          */
/* ------------------------------------------------------------------ */

public Action Event_RoundPreStart(Event event, const char[] name, bool dontBroadcast)
{
	if (!InPlay())
	{
		return Plugin_Continue;
	}
	g_iRoundSerial++;
	Trace("round_prestart (nothing done here)");
	return Plugin_Continue;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	g_bRoundLive      = false;
	g_bRoundOver      = false;
	g_bStandoff       = false;
	g_bLastHunterDone = false;
	Afk_OnRoundStart();
	RemoveLantern();

	if (!g_bActive)
	{
		return;
	}

	// Everything waits until the game has finished restarting the round
	Trace("round_start, setup in 0.1 s");
	CreateTimer(0.1, Timer_RoundSetup, g_iRoundSerial, TIMER_FLAG_NO_MAPCHANGE);
}

// Gets the round ready.
public Action Timer_RoundSetup(Handle timer, any serial)
{
	if (!g_bActive || serial != g_iRoundSerial)
	{
		return Plugin_Stop;
	}
	Trace("setup: loose items");
	Timer_RemoveObjectives(null);

	if (!InPlay())
	{
		g_bWitching = false;
		Trace("setup: light (not in play)");
		SetMapLight();
		Trace("setup: done");
		return Plugin_Stop;
	}

	Trace("setup: teams");
	AssignTeams(true);

	g_iRoundsAll++;
	int every = cvWitchingEvery.IntValue;
	g_bWitching = (every > 0 && (g_iRoundsAll % every) == 0) || g_bForceWitch;
	g_bForceWitch = false;
	Trace("setup: fog");
	MakeFog();
	Trace("setup: light");
	SetMapLight();
	Trace("setup: player fog");
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			ApplyFog(i);
		}
	}
	Trace("setup: done");
	return Plugin_Stop;
}

// Takes the bomb and hostages away.
public Action Timer_RemoveObjectives(Handle timer)
{
	if (!g_bActive)
	{
		return Plugin_Stop;
	}
	// Only loose items. The bomb sites and hostage points are part of the map and
	// the game (and its bots) keep pointers to them; deleting those froze the
	// server at the next round restart. No bomb is handed out and no hostages
	// spawn (mp_hostages_max 0), so the sites are harmless left where they are.
	static const char kill[][] =
	{
		"weapon_c4", "item_defuser"
	};
	for (int k = 0; k < sizeof(kill); k++)
	{
		int ent = -1;
		while ((ent = FindEntityByClassname(ent, kill[k])) != -1)
		{
			AcceptEntityInput(ent, "Kill");
		}
	}
	return Plugin_Stop;
}

// The hunt begins.
public void Event_FreezeEnd(Event event, const char[] name, bool dontBroadcast)
{
	if (!InPlay() || CountPlaying() < 2)
	{
		g_bCounting = false;
		return;
	}

	g_bRoundLive   = true;
	g_fRoundEndsAt = GetGameTime() + float(GameRules_GetProp("m_iRoundTime"));

	int playing = CountPlaying();
	bool wasCounting = g_bCounting;
	g_bCounting = (playing >= cvMinPlayers.IntValue);
	for (int i = 1; i <= MaxClients; i++)
	{
		g_bScoreSaved[i] = false;
		if (!g_bCounting && IsClientInGame(i))
		{
			g_iSavedFrags[i]  = GetClientFrags(i);
			g_iSavedDeaths[i] = GetClientDeaths(i);
			g_bScoreSaved[i]  = true;
		}
	}
	if (!g_bCounting)
	{
		PrintToChatAll("%sPractice round. The match starts counting at %d players (%d here now).", PREFIX, cvMinPlayers.IntValue, playing);
	}
	else if (!wasCounting && g_iRoundsPlayed == 0)
	{
		g_iTeamWins[TEAM_GHOST] = 0;
		g_iTeamWins[TEAM_HUNTER] = 0;
		ShowTeamScores();
		GD_OnMatchReset();
		for (int i = 1; i <= MaxClients; i++)
		{
			g_iSurvived[i] = 0;
			if (IsClientInGame(i))
			{
				SetEntProp(i, Prop_Data, "m_iFrags", 0);
				SetEntProp(i, Prop_Data, "m_iDeaths", 0);
			}
		}
		PrintToChatAll("%s\x10%d players are here. The match is on!\x01 %d rounds.", PREFIX, playing, cvRounds.IntValue);
	}
	g_fNextLantern = GetGameTime() + cvLanternEvery.FloatValue;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || !IsPlayerAlive(i))
		{
			continue;
		}
		if (GetClientTeam(i) == TEAM_GHOST)
		{
			PrintToChat(i, "%sYou are a \x10GHOST\x01. Knife the hunters to turn them into ghosts. They can barely see you.", PREFIX);
			PrintCenterText(i, "You are a GHOST");
		}
		else if (GetClientTeam(i) == TEAM_HUNTER)
		{
			PrintToChat(i, "%sYou are a \x0BHUNTER\x01. Survive until the timer runs out. Keep moving or the ghosts will sense you.", PREFIX);
			PrintToChat(i, "%sBuy anywhere for the first 25 seconds: any pistol or the SSG 08 (Scout).", PREFIX);
			PrintCenterText(i, "You are a HUNTER");
			GetClientAbsOrigin(i, g_fAnchor[i]);
			g_iCampSeconds[i] = 0;

			// Now and then a hunter has seen it all before
			if (GetRandomFloat(0.0, 100.0) < cvQuipChance.FloatValue)
			{
				DataPack quip;
				CreateDataTimer(GetRandomFloat(0.3, 1.5), Timer_Quip, quip, TIMER_FLAG_NO_MAPCHANGE);
				quip.WriteCell(GetClientUserId(i));
				quip.WriteCell(g_iRoundSerial);
			}
		}
	}

	if (g_bWitching)
	{
		EmitSoundToAll("*" ... SND ... "witching_hour.wav", SOUND_FROM_PLAYER, SNDCHAN_STATIC, SNDLEVEL_NONE);
		PrintToChatAll("%s\x02WITCHING HOUR.\x01 The lights are out this round.", PREFIX);
	}
}

public Action Timer_Quip(Handle timer, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	if (client > 0 && pack.ReadCell() == g_iRoundSerial && IsHunter(client))
	{
		EmitSoundToAll("*" ... SND ... "here_we_go_again.wav", client, SNDCHAN_VOICE, SNDLEVEL_NORMAL);
	}
	return Plugin_Stop;
}

// The round is over: puts the scores back to what they should be.
public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	Trace("round_end");
	g_bRoundLive = false;
	g_bRoundOver = true;
	if (g_bActive && !g_bCounting)
	{
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsClientInGame(i) && g_bScoreSaved[i])
			{
				SetEntProp(i, Prop_Data, "m_iFrags", g_iSavedFrags[i]);
				SetEntProp(i, Prop_Data, "m_iDeaths", g_iSavedDeaths[i]);
			}
			g_bScoreSaved[i] = false;
		}
	}
	if (g_bActive)
	{
		RequestFrame(Frame_ShowScores);   // after the game has added its own point
	}
	RemoveLantern();
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			RemoveGlow(i);
			g_bHaunted[i] = false;
		}
	}
	if (g_bActive && g_bWitching)
	{
		g_bWitching = false;
		SetMapLight();
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsClientInGame(i))
			{
				ApplyFog(i);
			}
		}
	}
}

// Ends the round for one side. Hunters win on time, ghosts win when no hunters are left.
void EndRound(int winner)
{
	if (!g_bRoundLive)
	{
		return;
	}
	g_bRoundLive = false;
	g_bRoundOver = true;

	if (g_bCounting)
	{
		g_iTeamWins[winner]++;
	}
	Trace("ending the round, %s win", winner == TEAM_HUNTER ? "hunters" : "ghosts");
	EndRoundWith(winner == TEAM_HUNTER ? "EndRound_CounterTerroristsWin" : "EndRound_TerroristsWin", 5.0);
	Trace("round end sent");

	if (winner == TEAM_HUNTER)
	{
		int survivors = 0;
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsHunter(i))
			{
				survivors++;
				if (g_bCounting && !Afk_MarkedThisRound(i))   // away: not survived
				{
					g_iSurvived[i]++;
				}
			}
		}
		PrintToChatAll("%sTime is up. \x0B%d hunter%s survived\x01 the night.", PREFIX, survivors, survivors == 1 ? "" : "s");
	}
	else
	{
		PrintToChatAll("%sThe ghosts got everyone.", PREFIX);
	}

	if (!g_bCounting)
	{
		return;
	}
	g_iRoundsPlayed++;
	GD_OnCountedRoundEnd();
	if (g_iRoundsPlayed >= cvRounds.IntValue)
	{
		g_bMatchOver = true;
		CreateTimer(4.0, Timer_EndMatch, _, TIMER_FLAG_NO_MAPCHANGE);
	}
	else
	{
		PrintToChatAll("%sRound %d of %d done.", PREFIX, g_iRoundsPlayed, cvRounds.IntValue);
		// Vote for the next map going into the last round, so it is settled
		// before the end of match scoreboard covers the screen
		if (g_iRoundsPlayed == cvRounds.IntValue - 1 && cvRotate.BoolValue && !g_bMapVoteStarted)
		{
			StartMapVote();
		}
	}
}

// Ends the round through game_round_end, the entity maps use to end rounds.
// The game handles it itself, so nothing here depends on SourceMod's gamedata
// for this game build matching.
void EndRoundWith(const char[] input, float delay)
{
	int ent = CreateEntityByName("game_round_end");
	if (ent == -1)
	{
		LogError("Ghost Hunt: could not create game_round_end, the round cannot be ended");
		return;
	}
	DispatchSpawn(ent);
	SetVariantFloat(delay);
	AcceptEntityInput(ent, input);
	AcceptEntityInput(ent, "Kill");
}

// The scoreboard shows the Ghost Hunt match score: counted rounds only
void ShowTeamScores()
{
	SetTeamScore(TEAM_GHOST, g_iTeamWins[TEAM_GHOST]);
	SetTeamScore(TEAM_HUNTER, g_iTeamWins[TEAM_HUNTER]);
}

public void Frame_ShowScores(any data)
{
	if (g_bActive)
	{
		ShowTeamScores();
	}
}

// Ends the match and shows the best player.
public Action Timer_EndMatch(Handle timer)
{
	int ent = CreateEntityByName("game_end");
	if (ent != -1)
	{
		DispatchSpawn(ent);
		AcceptEntityInput(ent, "EndGame");
	}

	// Top player: most rounds survived as a hunter, then most kills
	int best = 0, bestScore = -1;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) > TEAM_SPEC)
		{
			int s = g_iSurvived[i] * 1000 + GetClientFrags(i);
			if (s > bestScore)
			{
				bestScore = s;
				best = i;
			}
		}
	}
	if (best > 0)
	{
		PrintToChatAll("%sMatch over. Top player: \x10%N\x01, survived %d round%s with %d kills.", PREFIX, best,
			g_iSurvived[best], g_iSurvived[best] == 1 ? "" : "s", GetClientFrags(best));
	}

	// End of match drops: as many as a normal match, Halloween skins only (ghosthunt/drops_grant.sp)
	GD_GrantMatchDrops();

	if (cvRotate.BoolValue)
	{
		if (!g_bMapVoteStarted)
		{
			StartMapVote();
		}
		else if (!IsVoteInProgress() && g_sNextMap[0] != '\0')
		{
			char nice[64];
			NiceMapName(g_sNextMap, nice, sizeof(nice));
			PrintToChatAll("%sNext map: \x10%s\x01", PREFIX, nice);
		}
		// Change map just before the game would restart the match on this map
		ConVar delay = FindConVar("mp_match_restart_delay");
		float wait = (delay != null) ? delay.FloatValue - 2.0 : 13.0;
		float voteDone = cvVoteSeconds.FloatValue + 3.0;
		if (wait < voteDone)
		{
			wait = voteDone;
		}
		CreateTimer(wait, Timer_NextMap, _, TIMER_FLAG_NO_MAPCHANGE);
	}
	return Plugin_Stop;
}
