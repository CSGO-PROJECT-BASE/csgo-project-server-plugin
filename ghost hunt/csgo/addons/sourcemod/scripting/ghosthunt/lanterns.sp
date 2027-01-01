/**
 * =============================================================================
 * Ghost Hunt — lanterns.sp
 *
 * Soul lanterns.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Soul lanterns                                                       */
/* ------------------------------------------------------------------ */

// Looks whether a hunter reached the lantern.
void LanternTick(float now)
{
	int sprite = EntRefToEntIndex(g_iLanternSprite);
	if (sprite != INVALID_ENT_REFERENCE)
	{
		if (now >= g_fLanternGone)
		{
			RemoveLantern();
			return;
		}
		for (int i = 1; i <= MaxClients; i++)
		{
			if (!IsHunter(i))
			{
				continue;
			}
			float pos[3];
			GetClientAbsOrigin(i, pos);
			pos[2] += 32.0;
			if (GetVectorDistance(pos, g_fLanternPos) <= 80.0)
			{
				TakeLantern(i);
				return;
			}
		}
		return;
	}

	if (cvLanternEvery.FloatValue <= 0.0 || now < g_fNextLantern)
	{
		return;
	}
	g_fNextLantern = now + cvLanternEvery.FloatValue;
	SpawnLantern(now);
}

// Puts a lantern somewhere on the map.
void SpawnLantern(float now)
{
	if (g_iSampleCount == 0)
	{
		return;
	}

	// Somewhere hunters have been, but away from where they are now
	int chosen = -1;
	for (int tries = 0; tries < 24 && chosen == -1; tries++)
	{
		int s = GetRandomInt(0, g_iSampleCount - 1);
		bool ok = true;
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsHunter(i))
			{
				float pos[3];
				GetClientAbsOrigin(i, pos);
				if (GetVectorDistance(pos, g_fSamples[s]) < 700.0)
				{
					ok = false;
					break;
				}
			}
		}
		if (ok)
		{
			chosen = s;
		}
	}
	if (chosen == -1)
	{
		chosen = GetRandomInt(0, g_iSampleCount - 1);
	}

	float pos[3];
	pos = g_fSamples[chosen];
	SpawnLanternAt(pos, now);
}

// Makes the lantern on this place.
void SpawnLanternAt(const float ground[3], float now)
{
	RemoveLantern();
	g_fLanternPos = ground;
	g_fLanternPos[2] += 40.0;

	int sprite = CreateEntityByName("env_sprite");
	if (sprite == -1)
	{
		return;
	}
	DispatchKeyValue(sprite, "model", "sprites/glow01.vmt");
	DispatchKeyValue(sprite, "rendermode", "5");
	DispatchKeyValue(sprite, "rendercolor", "255 150 40");
	DispatchKeyValue(sprite, "renderamt", "255");
	DispatchKeyValue(sprite, "scale", "0.7");
	DispatchKeyValue(sprite, "spawnflags", "1");
	DispatchSpawn(sprite);
	TeleportEntity(sprite, g_fLanternPos, NULL_VECTOR, NULL_VECTOR);
	AcceptEntityInput(sprite, "ShowSprite");
	g_iLanternSprite = EntIndexToEntRef(sprite);

	int light = CreateEntityByName("light_dynamic");
	if (light != -1)
	{
		DispatchKeyValue(light, "_light", "255 140 40 255");
		DispatchKeyValue(light, "brightness", "3");
		DispatchKeyValue(light, "distance", "260");
		DispatchKeyValue(light, "style", "6");   // gentle flicker
		DispatchSpawn(light);
		TeleportEntity(light, g_fLanternPos, NULL_VECTOR, NULL_VECTOR);
		AcceptEntityInput(light, "TurnOn");
		g_iLanternLight = EntIndexToEntRef(light);
	}

	g_fLanternGone = now + 30.0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) == TEAM_HUNTER)
		{
			PrintToChat(i, "%sA \x10soul lantern\x01 has appeared somewhere on the map.", PREFIX);
		}
	}
}

// A hunter took the lantern.
void TakeLantern(int client)
{
	RemoveLantern();

	int hp = GetClientHealth(client) + cvLanternHeal.IntValue;
	if (hp > 100 && GetClientHealth(client) <= 100)
	{
		hp = 100;
	}
	if (hp > GetClientHealth(client))
	{
		SetEntityHealth(client, hp);
	}

	float until = GetGameTime() + cvLanternReveal.FloatValue;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsGhost(i))
		{
			g_fRevealUntil[i] = until;
			MakeGlow(i);
		}
		if (IsClientInGame(i) && GetClientTeam(i) == TEAM_HUNTER)
		{
			EmitSoundToClient(i, "*" ... SND ... "lantern.wav", SOUND_FROM_PLAYER, SNDCHAN_STATIC, SNDLEVEL_NONE);
		}
	}
	PrintToChatAll("%s\x0B%N\x01 found a soul lantern. Every ghost is shown for %.0f seconds.", PREFIX, client, cvLanternReveal.FloatValue);
}

void RemoveLantern()
{
	int ent = EntRefToEntIndex(g_iLanternSprite);
	if (ent != INVALID_ENT_REFERENCE)
	{
		AcceptEntityInput(ent, "Kill");
	}
	ent = EntRefToEntIndex(g_iLanternLight);
	if (ent != INVALID_ENT_REFERENCE)
	{
		AcceptEntityInput(ent, "Kill");
	}
	g_iLanternSprite = INVALID_ENT_REFERENCE;
	g_iLanternLight  = INVALID_ENT_REFERENCE;
	g_fNextLantern   = GetGameTime() + cvLanternEvery.FloatValue;
}
