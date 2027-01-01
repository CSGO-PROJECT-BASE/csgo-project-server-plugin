/**
 * =============================================================================
 * Ghost Hunt — testing.sp
 *
 * Admin test commands.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Testing                                                             */
/* ------------------------------------------------------------------ */

public void OnBotsChanged(ConVar cv, const char[] oldValue, const char[] newValue)
{
	if (g_bActive)
	{
		ApplyRules();
	}
}

bool TestReady(int client)
{
	if (client == 0 || !IsClientInGame(client))
	{
		ReplyToCommand(client, "[Ghost Hunt] Use this in game.");
		return false;
	}
	if (!InPlay())
	{
		ReplyToCommand(client, "[Ghost Hunt] Ghost Hunt is not running on this map.");
		return false;
	}
	return true;
}

public Action Cmd_TestGhost(int client, int args)
{
	if (TestReady(client))
	{
		MovePlayer(client, TEAM_GHOST, true);
		PrintToChat(client, "%sYou are a ghost now (test).", PREFIX);
	}
	return Plugin_Handled;
}

public Action Cmd_TestHunter(int client, int args)
{
	if (TestReady(client))
	{
		MovePlayer(client, TEAM_HUNTER, true);
		PrintToChat(client, "%sYou are a hunter now (test).", PREFIX);
	}
	return Plugin_Handled;
}

public Action Cmd_TestWitching(int client, int args)
{
	g_bForceWitch = true;
	ReplyToCommand(client, "[Ghost Hunt] The next round will be a Witching Hour round.");
	return Plugin_Handled;
}

public Action Cmd_TestLantern(int client, int args)
{
	if (TestReady(client))
	{
		if (!g_bRoundLive)
		{
			ReplyToCommand(client, "[Ghost Hunt] Wait until the round has started.");
			return Plugin_Handled;
		}
		float ang[3], fwd[3], pos[3];
		GetClientAbsOrigin(client, pos);
		GetClientEyeAngles(client, ang);
		ang[0] = 0.0;
		GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);
		pos[0] += fwd[0] * 150.0;
		pos[1] += fwd[1] * 150.0;
		SpawnLanternAt(pos, GetGameTime());
		g_fNextLantern = GetGameTime() + cvLanternEvery.FloatValue + 30.0;
		ReplyToCommand(client, "[Ghost Hunt] Soul lantern placed in front of you. Hunters can walk into it.");
	}
	return Plugin_Handled;
}

public Action Cmd_TestQuip(int client, int args)
{
	if (TestReady(client))
	{
		EmitSoundToAll("*" ... SND ... "here_we_go_again.wav", client, SNDCHAN_VOICE, SNDLEVEL_NORMAL);
	}
	return Plugin_Handled;
}

public Action Cmd_TestMapVote(int client, int args)
{
	if (IsVoteInProgress())
	{
		ReplyToCommand(client, "[Ghost Hunt] A vote is already running.");
		return Plugin_Handled;
	}
	StartMapVote();
	ReplyToCommand(client, "[Ghost Hunt] Map vote started. The map changes when the match ends.");
	return Plugin_Handled;
}
