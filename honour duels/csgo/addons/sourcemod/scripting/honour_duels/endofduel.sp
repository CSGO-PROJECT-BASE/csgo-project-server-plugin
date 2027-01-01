/**
 * =============================================================================
 * Honour Duels — endofduel.sp
 *
 * Ending, cancelling and clearing a duel.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* The end of a duel                                                   */
/* ------------------------------------------------------------------ */

// winner: 0 = A, 1 = B, -1 = nobody.
void EndDuel(int slot, int winner, const char[] how)
{
	delete g_hCountdown[slot];
	g_iState[slot] = STATE_ENDED;
	char winnerId[24];
	if (winner == -1)
	{
		strcopy(winnerId, sizeof(winnerId), "0");
	}
	else
	{
		strcopy(winnerId, sizeof(winnerId), g_sSteam[slot][winner]);
	}
	LogToGame("HonourDuel end duel=%s winner=%s a=%d b=%d ka=%d kb=%d hsa=%d hsb=%d how=%s", g_sDuelId[slot],
		winnerId, g_iScore[slot][0], g_iScore[slot][1], g_iKills[slot][0],
		g_iKills[slot][1], g_iHeadshots[slot][0], g_iHeadshots[slot][1], how);
	for (int s = 0; s < 2; s++)
	{
		int c = g_iClient[slot][s];
		if (c != 0 && IsClientInGame(c))
		{
			FreezePlayer(c, true);
			if (winner == -1)
			{
				PrintCenterText(c, "The duel is over  |  %d - %d", g_iScore[slot][s], g_iScore[slot][1 - s]);
			}
			else if (winner == s)
			{
				PrintCenterText(c, "YOU WIN THE HONOUR DUEL  |  %d - %d", g_iScore[slot][s], g_iScore[slot][1 - s]);
			}
			else
			{
				PrintCenterText(c, "Honour duel lost  |  %d - %d", g_iScore[slot][s], g_iScore[slot][1 - s]);
			}
			PrintToChat(c, "%sGG. %d - %d. The result is on both your profiles.", PREFIX, g_iScore[slot][s], g_iScore[slot][1 - s]);
		}
	}
	DataPack pack;
	CreateDataTimer(8.0, Timer_ClearEnded, pack, TIMER_FLAG_NO_MAPCHANGE);
	pack.WriteCell(slot);
	pack.WriteString(g_sDuelId[slot]);
}

public Action Timer_ClearEnded(Handle timer, DataPack pack)
{
	pack.Reset();
	int slot = pack.ReadCell();
	char id[64];
	pack.ReadString(id, sizeof(id));
	if (g_iState[slot] == STATE_ENDED && StrEqual(g_sDuelId[slot], id))
	{
		ReleaseDuel(slot, "GG. Your honour duel is over");
	}
	return Plugin_Stop;
}

void CancelDuel(int slot)
{
	LogToGame("HonourDuel cancelled duel=%s", g_sDuelId[slot]);
	ReleaseDuel(slot, "The honour duel was called off");
}

// Both players leave the server, and the arena is free again.
void ReleaseDuel(int slot, const char[] message)
{
	delete g_hCountdown[slot];
	for (int s = 0; s < 2; s++)
	{
		int c = g_iClient[slot][s];
		if (c != 0 && IsClientInGame(c))
		{
			g_iDuelOf[c] = -1;
			KickClient(c, "%s", message);
		}
	}
	if (g_iArena[slot] >= 0 && g_iArena[slot] < MAX_ARENAS && g_iArenaDuel[g_iArena[slot]] == slot)
	{
		g_iArenaDuel[g_iArena[slot]] = -1;
	}
	ClearDuel(slot);
}

// Puts one arena back to empty.
void ClearDuel(int slot)
{
	g_iState[slot] = STATE_FREE;
	g_sDuelId[slot][0] = '\0';
	for (int s = 0; s < 2; s++)
	{
		g_sSteam[slot][s][0] = '\0';
		g_iClient[slot][s] = 0;
		g_iScore[slot][s] = 0;
		g_iKills[slot][s] = 0;
		g_iHeadshots[slot][s] = 0;
	}
	g_iFirstTo[slot] = 10;
	g_sPrimary[slot][0] = '\0';
	g_sSecondary[slot][0] = '\0';
	g_iArena[slot] = -1;
	g_iCount[slot] = 0;
	g_bWentLive[slot] = false;
	g_fLeftAt[slot] = 0.0;
	g_iRound[slot] = 0;
}
