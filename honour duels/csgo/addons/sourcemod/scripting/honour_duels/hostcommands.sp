/**
 * =============================================================================
 * Honour Duels — hostcommands.sp
 *
 * The commands the host sends: hd_pair, hd_cancel and hd_status.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Commands from the host                                              */
/* ------------------------------------------------------------------ */

// Command from the host: these two duel here.
public Action Cmd_Pair(int args)
{
	if (args < 4)
	{
		PrintToServer("Usage: hd_pair <duel id> <steam64 A> <steam64 B> <first to> <main weapon or -> <pistol or ->");
		return Plugin_Handled;
	}
	char id[64], a[24], b[24], firstTo[8], primary[40], secondary[40];
	GetCmdArg(1, id, sizeof(id));
	GetCmdArg(2, a, sizeof(a));
	GetCmdArg(3, b, sizeof(b));
	GetCmdArg(4, firstTo, sizeof(firstTo));
	strcopy(primary, sizeof(primary), "weapon_ak47");
	strcopy(secondary, sizeof(secondary), "-");
	if (args >= 5) GetCmdArg(5, primary, sizeof(primary));
	if (args >= 6) GetCmdArg(6, secondary, sizeof(secondary));

	if (FindDuel(id) != -1)
	{
		LogToGame("HonourDuel paired duel=%s arena=%d", id, g_iArena[FindDuel(id)] + 1);
		return Plugin_Handled;
	}
	if (!IsSteam64(a) || !IsSteam64(b) || StrEqual(a, b))
	{
		LogToGame("HonourDuel refused duel=%s reason=bad", id);
		return Plugin_Handled;
	}
	if (DuelOfSteam(a) != -1 || DuelOfSteam(b) != -1)
	{
		LogToGame("HonourDuel refused duel=%s reason=busy", id);
		return Plugin_Handled;
	}
	int slot = -1;
	for (int i = 0; i < MAX_DUELS; i++)
	{
		if (g_iState[i] == STATE_FREE)
		{
			slot = i;
			break;
		}
	}
	int arena = FreeArena();
	if (slot == -1 || arena == -1 || CountDuels() >= 5)
	{
		LogToGame("HonourDuel refused duel=%s reason=full", id);
		return Plugin_Handled;
	}

	ClearDuel(slot);
	strcopy(g_sDuelId[slot], sizeof(g_sDuelId[]), id);
	strcopy(g_sSteam[slot][0], sizeof(g_sSteam[][]), a);
	strcopy(g_sSteam[slot][1], sizeof(g_sSteam[][]), b);
	g_iFirstTo[slot] = StringToInt(firstTo);
	if (g_iFirstTo[slot] < 1 || g_iFirstTo[slot] > 30)
	{
		g_iFirstTo[slot] = 10;
	}
	if (StrEqual(primary, "-"))
	{
		g_sPrimary[slot][0] = '\0';
	}
	else
	{
		strcopy(g_sPrimary[slot], sizeof(g_sPrimary[]), primary);
	}
	if (StrEqual(secondary, "-"))
	{
		g_sSecondary[slot][0] = '\0';
	}
	else
	{
		strcopy(g_sSecondary[slot], sizeof(g_sSecondary[]), secondary);
	}
	g_iArena[slot] = arena;
	g_iArenaDuel[arena] = slot;
	g_iState[slot] = STATE_WAITING;
	LogToGame("HonourDuel paired duel=%s arena=%d", id, arena + 1);

	// Either player may already be here.
	for (int c = 1; c <= MaxClients; c++)
	{
		if (IsClientInGame(c) && !IsFakeClient(c))
		{
			TryAttach(c);
		}
	}
	return Plugin_Handled;
}

// Command from the host: this duel is off.
public Action Cmd_Cancel(int args)
{
	char id[64];
	GetCmdArg(1, id, sizeof(id));
	if (StrEqual(id, "all"))
	{
		for (int i = 0; i < MAX_DUELS; i++)
		{
			if (g_iState[i] != STATE_FREE)
			{
				CancelDuel(i);
			}
		}
		return Plugin_Handled;
	}
	int slot = FindDuel(id);
	if (slot != -1)
	{
		CancelDuel(slot);
	}
	return Plugin_Handled;
}

// Command: shows every arena.
public Action Cmd_Status(int args)
{
	PrintToServer("Honour duels %s: %d arenas, %d duels", HD_VERSION, g_iArenas, CountDuels());
	char who[64];
	for (int a = 0; a < g_iArenas; a++)
	{
		if (g_iArenaDuel[a] == -1)
		{
			strcopy(who, sizeof(who), "free");
		}
		else
		{
			strcopy(who, sizeof(who), g_sDuelId[g_iArenaDuel[a]]);
		}
		PrintToServer("  arena %d: T end %.0f %.0f %.0f, CT end %.0f %.0f %.0f, %s", a + 1,
			g_fArenaPos[a][0][0], g_fArenaPos[a][0][1], g_fArenaPos[a][0][2],
			g_fArenaPos[a][1][0], g_fArenaPos[a][1][1], g_fArenaPos[a][1][2], who);
	}
	for (int i = 0; i < MAX_DUELS; i++)
	{
		if (g_iState[i] != STATE_FREE)
		{
			PrintToServer("  duel %s: %s %d - %d %s, state %d, arena %d", g_sDuelId[i], g_sSteam[i][0], g_iScore[i][0],
				g_iScore[i][1], g_sSteam[i][1], g_iState[i], g_iArena[i] + 1);
		}
	}
	return Plugin_Handled;
}
