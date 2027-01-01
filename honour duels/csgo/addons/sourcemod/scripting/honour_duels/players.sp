/**
 * =============================================================================
 * Honour Duels — players.sp
 *
 * Players joining, being put in their duel, leaving, and losing by not coming back.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Players coming and going                                            */
/* ------------------------------------------------------------------ */

public void OnClientPutInServer(int client)
{
	g_iDuelOf[client] = -1;
	SDKHook(client, SDKHook_OnTakeDamage, Hook_TakeDamage);
	SDKHook(client, SDKHook_WeaponCanUse, Hook_WeaponCanUse);
}

public void OnClientPostAdminCheck(int client)
{
	if (IsFakeClient(client) || !cvEnable.BoolValue)
	{
		return;
	}
	if (!TryAttach(client) && cvKickUnpaired.BoolValue)
	{
		PrintToChat(client, "%sWaiting for your honour duel...", PREFIX);
		g_hKickTimer[client] = CreateTimer(cvKickGrace.FloatValue, Timer_KickUnpaired, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
	}
}

public Action Timer_KickUnpaired(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client == 0)
	{
		return Plugin_Stop;
	}
	g_hKickTimer[client] = null;
	if (IsClientInGame(client) && g_iDuelOf[client] == -1)
	{
		KickClient(client, "This server is only for honour duels. Challenge someone from the CS:GO Project launcher");
	}
	return Plugin_Stop;
}

// Puts a player in their duel if the host has paired them. True when they have one.
bool TryAttach(int client)
{
	char steam[24];
	if (!GetClientAuthId(client, AuthId_SteamID64, steam, sizeof(steam), true))
	{
		return false;
	}
	int slot = DuelOfSteam(steam);
	if (slot == -1 || g_iState[slot] == STATE_ENDED)
	{
		return false;
	}
	int side = StrEqual(g_sSteam[slot][0], steam) ? 0 : 1;
	if (g_iClient[slot][side] == client)
	{
		return true;
	}
	g_iClient[slot][side] = client;
	g_iDuelOf[client] = slot;
	g_iSideOf[client] = side;
	delete g_hKickTimer[client];

	// Player A plays from the T end, player B from the CT end.
	int team = side == 0 ? TEAM_T : TEAM_CT;
	if (GetClientTeam(client) != team)
	{
		ChangeClientTeam(client, team);
	}
	PrintToChat(client, "%sYou are in arena %d. First to %d wins.", PREFIX, g_iArena[slot] + 1, g_iFirstTo[slot]);

	int other = g_iClient[slot][1 - side];
	if (g_fLeftAt[slot] > 0.0 && other != 0)
	{
		// Came back in time: carry on.
		g_fLeftAt[slot] = 0.0;
		PrintToChat(other, "%sYour opponent is back.", PREFIX);
	}
	if (other != 0 && (g_iState[slot] == STATE_WAITING))
	{
		CreateTimer(1.0, Timer_StartRound, slot, TIMER_FLAG_NO_MAPCHANGE);
	}
	else
	{
		// Wait at their end until the opponent joins.
		CreateTimer(0.2, Timer_Respawn, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
		PrintToChat(client, "%sWaiting for your opponent to join.", PREFIX);
	}
	return true;
}

// A player left: starts the clock for coming back.
public void OnClientDisconnect(int client)
{
	delete g_hKickTimer[client];
	int slot = g_iDuelOf[client];
	g_iDuelOf[client] = -1;
	if (slot == -1)
	{
		return;
	}
	int side = g_iSideOf[client];
	if (g_iClient[slot][side] == client)
	{
		g_iClient[slot][side] = 0;
	}
	if (g_iState[slot] == STATE_COUNTDOWN || g_iState[slot] == STATE_LIVE || (g_iState[slot] == STATE_WAITING && g_bWentLive[slot]))
	{
		delete g_hCountdown[slot];
		g_iState[slot] = STATE_WAITING;
		g_fLeftAt[slot] = GetGameTime();
		LogToGame("HonourDuel left duel=%s steam=%s", g_sDuelId[slot], g_sSteam[slot][side]);
		int other = g_iClient[slot][1 - side];
		if (other != 0)
		{
			PrintToChat(other, "%sYour opponent left. If they are not back in %d seconds, you win.", PREFIX, cvForfeit.IntValue);
			FreezePlayer(other, true);
		}
		DataPack pack;
		CreateDataTimer(cvForfeit.FloatValue, Timer_Forfeit, pack, TIMER_FLAG_NO_MAPCHANGE);
		pack.WriteCell(slot);
		pack.WriteString(g_sDuelId[slot]);
		pack.WriteFloat(g_fLeftAt[slot]);
	}
}

public Action Timer_Forfeit(Handle timer, DataPack pack)
{
	pack.Reset();
	int slot = pack.ReadCell();
	char id[64];
	pack.ReadString(id, sizeof(id));
	float leftAt = pack.ReadFloat();
	if (g_iState[slot] == STATE_FREE || g_iState[slot] == STATE_ENDED || !StrEqual(g_sDuelId[slot], id) || g_fLeftAt[slot] != leftAt)
	{
		return Plugin_Stop;   // came back, or the duel is gone
	}
	bool aHere = g_iClient[slot][0] != 0;
	bool bHere = g_iClient[slot][1] != 0;
	int winner = aHere && !bHere ? 0 : (bHere && !aHere ? 1 : -1);
	EndDuel(slot, winner, "forfeit");
	return Plugin_Stop;
}

// Only players with a duel may join a side.
public Action Listen_JoinTeam(int client, const char[] command, int argc)
{
	if (client == 0 || !IsClientInGame(client))
	{
		return Plugin_Continue;
	}
	int slot = g_iDuelOf[client];
	if (slot == -1)
	{
		// No duel: watch only.
		if (GetClientTeam(client) != TEAM_SPEC)
		{
			ChangeClientTeam(client, TEAM_SPEC);
		}
		return Plugin_Handled;
	}
	int team = g_iSideOf[client] == 0 ? TEAM_T : TEAM_CT;
	if (GetClientTeam(client) != team)
	{
		ChangeClientTeam(client, team);
		CreateTimer(0.2, Timer_Respawn, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
	}
	return Plugin_Handled;
}

public Action Listen_Block(int client, const char[] command, int argc)
{
	// No suicide to dodge a round.
	if (client > 0 && g_iDuelOf[client] != -1)
	{
		return Plugin_Handled;
	}
	return Plugin_Continue;
}
