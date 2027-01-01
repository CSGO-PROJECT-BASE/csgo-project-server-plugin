/**
 * =============================================================================
 * Ghost Hunt — spawning.sp
 *
 * Spawning players in random spots around the map.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Spawning                                                            */
/* ------------------------------------------------------------------ */

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_bActive)
	{
		return;
	}
	int userid = event.GetInt("userid");
	RequestFrame(Frame_AfterSpawn, userid);
}

// Gives a player what they need just after they appear.
public void Frame_AfterSpawn(int userid)
{
	int client = GetClientOfUserId(userid);
	if (client == 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
	{
		return;
	}

	if (!InPlay())
	{
		MakeNormal(client);
		if (!HasKnife(client))
		{
			GivePlayerItem(client, "weapon_knife");
		}
		return;
	}

	if (!g_bHasDmSpawns)
	{
		RandomSpawn(client);
	}

	if (GetClientTeam(client) == TEAM_GHOST)
	{
		Trace("spawn: %N as ghost", client);
		MakeGhost(client);
	}
	else if (GetClientTeam(client) == TEAM_HUNTER)
	{
		MakeNormal(client);
		// The game no longer hands out the default knife (see ApplyRules), so give it here
		if (!HasKnife(client))
		{
			GivePlayerItem(client, "weapon_knife");
		}
		GetClientAbsOrigin(client, g_fAnchor[client]);
		g_iCampSeconds[client] = 0;
		g_bHaunted[client] = false;
	}
	ApplyFog(client);
}

// Deathmatch style spawn for maps that have no deathmatch spawn points: any team
// spawn or anywhere hunters have walked, away from the other side and not on top of anyone.
void RandomSpawn(int client)
{
	int total = g_iSpawnSpotCount + g_iSampleCount;
	if (total == 0)
	{
		return;
	}
	int myTeam = GetClientTeam(client);
	float spot[3];
	bool found = false;
	for (int tries = 0; tries < 40 && !found; tries++)
	{
		int k = GetRandomInt(0, total - 1);
		spot = (k < g_iSpawnSpotCount) ? g_fSpawnSpots[k] : g_fSamples[k - g_iSpawnSpotCount];
		found = SpotIsClear(spot);
		for (int i = 1; i <= MaxClients && found; i++)
		{
			if (i == client || !IsClientInGame(i) || !IsPlayerAlive(i))
			{
				continue;
			}
			float pos[3];
			GetClientAbsOrigin(i, pos);
			float d = GetVectorDistance(pos, spot);
			if (d < 64.0 || (GetClientTeam(i) != myTeam && d < 700.0 && tries < 30))
			{
				found = false;
			}
		}
	}
	if (found)
	{
		float ang[3];
		ang[1] = GetRandomFloat(-180.0, 180.0);
		spot[2] += 4.0;
		TeleportEntity(client, spot, ang, view_as<float>({0.0, 0.0, 0.0}));
	}
}

// True when a standing player fits at this spot without touching the map
bool SpotIsClear(const float spot[3])
{
	float start[3], end[3];
	start = spot; end = spot;
	start[2] += 6.0; end[2] += 6.0;
	TR_TraceHullFilter(start, end, view_as<float>({-16.0, -16.0, 0.0}), view_as<float>({16.0, 16.0, 72.0}),
		MASK_PLAYERSOLID, Filter_NotPlayers);
	return !TR_DidHit();
}

public bool Filter_NotPlayers(int entity, int mask)
{
	return entity > MaxClients;
}
