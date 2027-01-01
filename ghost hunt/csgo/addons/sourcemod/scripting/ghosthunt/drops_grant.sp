/**
 * =============================================================================
 * Ghost Hunt — drops_grant.sp
 *
 * Who played enough rounds, and telling the host who earned drops at the end of
 * a match.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Who played                                                          */
/* ------------------------------------------------------------------ */

// Called at the end of every counted round
void GD_OnCountedRoundEnd()
{
	s_RoundsTotal++;
	char id[GD_AUTH_LEN];
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!GetSteam64(i, id, sizeof(id)) || GetClientTeam(i) < 2)
		{
			continue;
		}
		int rounds = 0;
		s_RoundsPresent.GetValue(id, rounds);
		// Away from keyboard: the round does not count for them. Still written
		// down, so someone away in every round is told why they got nothing.
		if (Afk_MarkedThisRound(i))
		{
			s_RoundsPresent.SetValue(id, rounds);
			continue;
		}
		s_RoundsPresent.SetValue(id, rounds + 1);
		if (g_iSurvived[i] > 0)
		{
			s_Won.SetValue(id, 1);
		}
	}
}

/* ------------------------------------------------------------------ */
/* Giving the drops at the end of a match                              */
/* ------------------------------------------------------------------ */

// False, with the reason in the error log and told to `client` if given, when
// drops are switched off or there is nowhere to send them.
bool DropsReady(int client = -1)
{
	char problem[192];
	problem[0] = '\0';
	char check[256];
	if (SettingInt("csgop_rewards_enabled", 1) == 0)
	{
		strcopy(problem, sizeof(problem), "csgop_rewards_enabled is 0 (drops are switched off on this server)");
	}
	Setting("csgop_rewards_url", check, sizeof(check));
	if (problem[0] == '\0' && check[0] == '\0')
	{
		strcopy(problem, sizeof(problem), "csgop_rewards_url is not set");
	}
	if (problem[0] == '\0' && !HttpReady())
	{
		strcopy(problem, sizeof(problem), "the SteamWorks extension is not loaded");
	}
	if (problem[0] == '\0')
	{
		return true;
	}
	LogError("Ghost Hunt drops: no drops, because %s. Type sm_gh_drops_check for details.", problem);
	if (client != -1)
	{
		ReplyToCommand(client, "[Ghost Hunt] No drops, because %s. Type sm_gh_drops_check for details.", problem);
	}
	return false;
}

// Asks the host to give the drops after a match.
void GD_GrantMatchDrops()
{
	if (!cvDrops.BoolValue)
	{
		LogMessage("Ghost Hunt drops: csgop_gh_drops is 0, so no drops");
		return;
	}
	if (!DropsReady())
	{
		return;
	}
	PrintToChatAll("%sMatch drops are on their way.", PREFIX);
	ConVar hostport = FindConVar("hostport");
	int port = hostport != null ? hostport.IntValue : 0;
	int now = GetTime();
	char claimKey[64], body[GD_REPORT_LEN];
	Format(claimKey, sizeof(claimKey), "ghosthunt:%d:%d", port, now);
	StartReport(body, sizeof(body), claimKey);
	int players = 0;

	float share = cvDropsMinShare.FloatValue;
	int needed = (share > 0.0 && s_RoundsTotal > 0) ? RoundToCeil(float(s_RoundsTotal) * share) : 0;
	if (needed < 1)
	{
		needed = 1;   // nobody is paid for a match they were away for all of
	}

	StringMapSnapshot snap = s_RoundsPresent.Snapshot();
	char id[GD_AUTH_LEN];
	for (int i = 0; i < snap.Length && players < GD_REPORT_PLAYERS; i++)
	{
		snap.GetKey(i, id, sizeof(id));
		int rounds = 0;
		s_RoundsPresent.GetValue(id, rounds);
		if (rounds < needed)
		{
			int client = ClientBySteam64(id);
			if (client != -1)
			{
				PrintToChat(client, "%sNo drops this time: %d of %d rounds counted for you, and drops need at least %d.", PREFIX, rounds, s_RoundsTotal, needed);
			}
			continue;
		}
		int won = 0;
		s_Won.GetValue(id, won);
		AddPlayer(body, sizeof(body), id, won != 0);
		players++;
	}
	delete snap;
	if (players > 0)
	{
		KeepAndSend(claimKey, body);
	}
}
