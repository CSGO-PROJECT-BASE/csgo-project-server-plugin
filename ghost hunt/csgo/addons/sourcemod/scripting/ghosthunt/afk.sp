/**
 * =============================================================================
 * Ghost Hunt — afk.sp
 *
 * Away from keyboard (19 Dec 2026): a round a player was away in does not count
 * for them, not as a round survived and not towards the rounds drops need.
 *
 * The main plugin is unloaded on Ghost Hunt maps, so its own rule (afk.sp there)
 * does not run. This is the same rule with the same limits (csgop_afk_seconds and
 * csgop_afk_warn_seconds, 40 and 25):
 *   - Time alive with no input adds up, across rounds too, and goes back to zero
 *     the moment a key is pressed or let go, or the mouse moves at all. A key held
 *     down the whole time is not input.
 *   - Freeze time counts. Being dead, and the seconds between two rounds, do not.
 *   - 40 seconds marks the player away for that round, at most once a round.
 *
 * In Ghost Hunt that means:
 *   - A hunter holding still is fine as long as they look around at all.
 *   - Ghosts are judged like hunters, whenever they are alive.
 *   - A dead or just turned player is not judged until they are back, and turning
 *     into a ghost does not clear or add any time.
 * Nobody is removed from the server for it: a Ghost Hunt match has no bans.
 * =============================================================================
 */

static int  s_AfkLastButtons[MAXPLAYERS + 1];
static bool s_AfkInput[MAXPLAYERS + 1];         // any input since the last check
static int  s_AfkIdleSeconds[MAXPLAYERS + 1];   // seconds alive with no input
static bool s_AfkMarkedThisRound[MAXPLAYERS + 1];
static int  s_AfkLimit = 40;
static int  s_AfkWarn = 25;

// The same settings the main plugin uses on this server, read once a map
void Afk_LoadSettings()
{
	s_AfkLimit = SettingInt("csgop_afk_seconds", 40);
	s_AfkWarn  = SettingInt("csgop_afk_warn_seconds", 25);
}

void Afk_ClearClient(int client)
{
	s_AfkLastButtons[client] = 0;
	s_AfkInput[client] = false;
	s_AfkIdleSeconds[client] = 0;
	s_AfkMarkedThisRound[client] = false;
}

void Afk_OnRoundStart()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		s_AfkMarkedThisRound[i] = false;
	}
}

bool Afk_MarkedThisRound(int client)
{
	return s_AfkMarkedThisRound[client];
}

// Called for every player command, so kept as cheap as possible
public void OnPlayerRunCmdPre(int client, int buttons, int impulse, const float vel[3], const float angles[3], int weapon, int subtype, int cmdnum, int tickcount, int seed, const int mouse[2])
{
	if (buttons != s_AfkLastButtons[client] || mouse[0] != 0 || mouse[1] != 0)
	{
		s_AfkLastButtons[client] = buttons;
		s_AfkInput[client] = true;
	}
}

// Whether time counts now: a round that counts, or the freeze time before one
static bool AfkCounting()
{
	if (s_AfkLimit <= 0 || !InPlay() || g_bRoundOver)
	{
		return false;
	}
	return g_bRoundLive ? g_bCounting : CountPlaying() >= cvMinPlayers.IntValue;
}

// Finds players who stand still.
public Action Timer_Afk(Handle timer)
{
	bool counting = AfkCounting();
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i))
		{
			continue;
		}
		if (s_AfkInput[i])
		{
			s_AfkInput[i] = false;
			s_AfkIdleSeconds[i] = 0;
			continue;
		}
		if (!counting || !IsPlayerAlive(i) || GetClientTeam(i) < TEAM_GHOST)
		{
			continue;
		}
		if (s_AfkIdleSeconds[i] < s_AfkLimit)
		{
			s_AfkIdleSeconds[i]++;
		}
		int idle = s_AfkIdleSeconds[i];
		if (idle >= s_AfkLimit)
		{
			// Already marked this round: hold here, and the mark for the next
			// round comes on the first second of it.
			if (!s_AfkMarkedThisRound[i])
			{
				s_AfkIdleSeconds[i] = 0;
				s_AfkMarkedThisRound[i] = true;
				LogMessage("Ghost Hunt: %L was away from keyboard, this round does not count for them", i);
				ClientCommand(i, "play buttons/blip1.wav");
				PrintCenterText(i, "You were marked away from keyboard");
				PrintToChat(i, "%sYou were marked \x02away from keyboard\x01. This round does not count towards your drops.", PREFIX);
			}
		}
		else if (s_AfkWarn > 0 && idle >= s_AfkWarn && !s_AfkMarkedThisRound[i])
		{
			if (idle == s_AfkWarn)
			{
				ClientCommand(i, "play buttons/blip1.wav");
				PrintToChat(i, "%s\x02Are you there?\x01 Move your mouse or press a key, or this round will not count towards your drops.", PREFIX);
			}
			PrintCenterText(i, "Away check: move in %d seconds", s_AfkLimit - idle);
		}
	}
	return Plugin_Continue;
}
