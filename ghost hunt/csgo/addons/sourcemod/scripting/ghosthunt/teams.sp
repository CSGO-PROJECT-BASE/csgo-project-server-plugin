/**
 * =============================================================================
 * Ghost Hunt — teams.sp
 *
 * Who is a ghost and who is a hunter: picking the starting ghosts and moving
 * players between the sides.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Teams                                                               */
/* ------------------------------------------------------------------ */

int StartingGhosts(int players)
{
	if (players < 2)
	{
		return 0;
	}
	if (players >= cvThreeGhostsAt.IntValue)
	{
		return 3;
	}
	if (players >= cvTwoGhostsAt.IntValue)
	{
		return 2;
	}
	return 1;
}

// Picks the starting ghosts, favouring players who have started as a ghost
// the fewest times, and puts everyone else on the hunters.
// Moves a player to the other side with the game's own team change. CS_SwitchTeam
// was used before, but it depends on SourceMod's lookup table for this exact game
// build and froze the server whenever it ran. The game's own change kills a living
// player, so that death is hidden from the kill feed, ignored by Ghost Hunt and
// taken back off their score, and they are respawned straight away.
void MovePlayer(int client, int team, bool respawn)
{
	if (!IsClientInGame(client) || GetClientTeam(client) == team)
	{
		return;
	}
	int frags  = GetClientFrags(client);
	int deaths = GetClientDeaths(client);
	g_bQuietMove[client] = true;
	ChangeClientTeam(client, team);
	g_bQuietMove[client] = false;
	SetEntProp(client, Prop_Data, "m_iFrags", frags);
	SetEntProp(client, Prop_Data, "m_iDeaths", deaths);
	if (respawn && !IsPlayerAlive(client))
	{
		CS_RespawnPlayer(client);
	}
}

public Action Event_PlayerDeathPre(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	if (victim > 0 && g_bQuietMove[victim])
	{
		event.BroadcastDisabled = true;   // no kill feed line for a team move
	}
	return Plugin_Continue;
}

// Picks who starts as a ghost.
void AssignTeams(bool respawn)
{
	int list[MAXPLAYERS + 1];
	int count = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			int team = GetClientTeam(i);
			if (team == TEAM_GHOST || team == TEAM_HUNTER)
			{
				list[count++] = i;
			}
		}
	}

	int ghosts = StartingGhosts(count);

	// Shuffle, then sort by how often each has started as a ghost
	for (int i = count - 1; i > 0; i--)
	{
		int j = GetRandomInt(0, i);
		int t = list[i]; list[i] = list[j]; list[j] = t;
	}
	for (int i = 1; i < count; i++)
	{
		int v = list[i];
		int j = i - 1;
		while (j >= 0 && g_iGhostStarts[list[j]] > g_iGhostStarts[v])
		{
			list[j + 1] = list[j];
			j--;
		}
		list[j + 1] = v;
	}

	for (int k = 0; k < count; k++)
	{
		int client = list[k];
		int want = (k < ghosts) ? TEAM_GHOST : TEAM_HUNTER;
		if (k < ghosts)
		{
			g_iGhostStarts[client]++;
		}
		if (GetClientTeam(client) != want)
		{
			Trace("teams: moving %N to %s", client, want == TEAM_GHOST ? "ghosts" : "hunters");
			MovePlayer(client, want, respawn);
			Trace("teams: moved");
		}
	}
}

// Players cannot pick their own side. Someone joining mid round comes in as a ghost.
public Action Cmd_JoinTeam(int client, const char[] command, int argc)
{
	if (!InPlay() || client == 0 || !IsClientInGame(client))
	{
		return Plugin_Continue;
	}
	char arg[8];
	GetCmdArg(1, arg, sizeof(arg));
	int want = StringToInt(arg);
	if (want == TEAM_SPEC)
	{
		return Plugin_Continue;
	}

	int current = GetClientTeam(client);
	if (current == TEAM_GHOST || current == TEAM_HUNTER)
	{
		PrintToChat(client, "%sSides are picked for you in Ghost Hunt.", PREFIX);
		return Plugin_Handled;
	}

	if (g_bRoundLive)
	{
		ChangeClientTeam(client, TEAM_GHOST);
		PrintToChat(client, "%sYou joined mid round, so you come in as a ghost.", PREFIX);
		ScheduleRespawn(client);
	}
	else
	{
		ChangeClientTeam(client, TEAM_HUNTER);
	}
	return Plugin_Handled;
}
