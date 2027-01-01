/**
 * =============================================================================
 * Honour Duels — arenas.sp
 *
 * Finding the arenas on the map, and picking a free one.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Finding the arenas                                                  */
/* ------------------------------------------------------------------ */

public Action Timer_FindArenas(Handle timer)
{
	FindArenas();
	char map[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	LogToGame("HonourDuel arenas count=%d map=%s", g_iArenas, map);
	if (g_iArenas < 5)
	{
		LogMessage("Only %d arenas found on %s. Honour duels want a multi 1v1 map with 5 or more.", g_iArenas, map);
	}
	return Plugin_Stop;
}

// Finds the arenas of the map from its spawn points.
void FindArenas()
{
	float spawnPos[2][MAX_SPAWNS][3];
	float spawnAng[2][MAX_SPAWNS][3];
	int count[2];
	char classes[2][] = { "info_player_terrorist", "info_player_counterterrorist" };

	for (int side = 0; side < 2; side++)
	{
		int ent = -1;
		while ((ent = FindEntityByClassname(ent, classes[side])) != -1 && count[side] < MAX_SPAWNS)
		{
			GetEntPropVector(ent, Prop_Data, "m_vecOrigin", spawnPos[side][count[side]]);
			GetEntPropVector(ent, Prop_Data, "m_angRotation", spawnAng[side][count[side]]);
			count[side]++;
		}
	}

	// Spawns of one side close together are one end of an arena.
	int clusterOf[2][MAX_SPAWNS];
	float center[2][MAX_SPAWNS][3];
	int firstSpawn[2][MAX_SPAWNS];
	int clusters[2];
	for (int side = 0; side < 2; side++)
	{
		for (int i = 0; i < count[side]; i++)
		{
			clusterOf[side][i] = -1;
		}
		for (int i = 0; i < count[side]; i++)
		{
			if (clusterOf[side][i] != -1)
			{
				continue;
			}
			int c = clusters[side]++;
			clusterOf[side][i] = c;
			firstSpawn[side][c] = i;
			bool grew = true;
			while (grew)
			{
				grew = false;
				for (int j = 0; j < count[side]; j++)
				{
					if (clusterOf[side][j] != -1)
					{
						continue;
					}
					for (int k = 0; k < count[side]; k++)
					{
						if (clusterOf[side][k] == c && GetVectorDistance(spawnPos[side][j], spawnPos[side][k]) <= CLUSTER_UNITS)
						{
							clusterOf[side][j] = c;
							grew = true;
							break;
						}
					}
				}
			}
		}
		for (int c = 0; c < clusters[side]; c++)
		{
			float sum[3];
			int n = 0;
			for (int i = 0; i < count[side]; i++)
			{
				if (clusterOf[side][i] == c)
				{
					sum[0] += spawnPos[side][i][0];
					sum[1] += spawnPos[side][i][1];
					sum[2] += spawnPos[side][i][2];
					n++;
				}
			}
			if (n > 0)
			{
				center[side][c][0] = sum[0] / float(n);
				center[side][c][1] = sum[1] / float(n);
				center[side][c][2] = sum[2] / float(n);
			}
		}
	}

	// Each T end is matched with a CT end: one it can see first, then the
	// nearest. Done greedily, best pair first, each end used once.
	bool usedT[MAX_SPAWNS];
	bool usedCT[MAX_SPAWNS];
	g_iArenas = 0;
	while (g_iArenas < MAX_ARENAS)
	{
		int bestT = -1, bestCT = -1;
		float bestScore = 0.0;
		for (int t = 0; t < clusters[0]; t++)
		{
			if (usedT[t])
			{
				continue;
			}
			for (int ct = 0; ct < clusters[1]; ct++)
			{
				if (usedCT[ct])
				{
					continue;
				}
				float d = GetVectorDistance(center[0][t], center[1][ct]);
				float score = d + (CanSee(center[0][t], center[1][ct]) ? 0.0 : 100000.0);
				if (bestT == -1 || score < bestScore)
				{
					bestT = t;
					bestCT = ct;
					bestScore = score;
				}
			}
		}
		if (bestT == -1)
		{
			break;
		}
		usedT[bestT] = true;
		usedCT[bestCT] = true;
		int a = g_iArenas++;
		int ts = firstSpawn[0][bestT];
		int cs = firstSpawn[1][bestCT];
		for (int k = 0; k < 3; k++)
		{
			g_fArenaPos[a][0][k] = spawnPos[0][ts][k];
			g_fArenaAng[a][0][k] = spawnAng[0][ts][k];
			g_fArenaPos[a][1][k] = spawnPos[1][cs][k];
			g_fArenaAng[a][1][k] = spawnAng[1][cs][k];
		}
		g_iArenaDuel[a] = -1;
	}
	// Duels that were running keep their arena number if it still exists.
	for (int i = 0; i < MAX_DUELS; i++)
	{
		if (g_iState[i] != STATE_FREE && g_iArena[i] >= 0 && g_iArena[i] < g_iArenas)
		{
			g_iArenaDuel[g_iArena[i]] = i;
		}
	}
}

bool CanSee(const float a[3], const float b[3])
{
	float from[3], to[3];
	for (int k = 0; k < 3; k++)
	{
		from[k] = a[k];
		to[k] = b[k];
	}
	from[2] += 64.0;
	to[2] += 64.0;
	TR_TraceRayFilter(from, to, MASK_SOLID_BRUSHONLY, RayType_EndPoint, Filter_WorldOnly);
	return !TR_DidHit();
}

public bool Filter_WorldOnly(int entity, int mask)
{
	return entity == 0;
}

// A random free arena, so duels do not all happen in arena 1.
int FreeArena()
{
	int freeList[MAX_ARENAS];
	int n = 0;
	for (int a = 0; a < g_iArenas; a++)
	{
		if (g_iArenaDuel[a] == -1)
		{
			freeList[n++] = a;
		}
	}
	return n == 0 ? -1 : freeList[GetRandomInt(0, n - 1)];
}
