/**
 * =============================================================================
 * Ghost Hunt — reveal.sp
 *
 * Showing players: the ghost outline through walls, and who is on the radar.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Radar: ghosts never show, haunted hunters always show to ghosts     */
/* ------------------------------------------------------------------ */

public void Hook_PostThinkPost(int client)
{
	if (g_bActive)
	{
		// The game puts the map's own fog and colour back on every player each
		// frame, which is why the fog and darkness never showed. Put ours back after it.
		ApplyFog(client);
	}

	if (!InPlay() || !IsPlayerAlive(client))
	{
		return;
	}
	int team = GetClientTeam(client);
	float now = GetGameTime();

	if (team == TEAM_GHOST)
	{
		if (now < g_fRevealUntil[client])
		{
			GhostReveal(client, true);   // the game can reset this, so every frame
			return;
		}
		SetEntProp(client, Prop_Send, "m_bSpotted", 0);
		SetEntProp(client, Prop_Send, "m_bSpottedByMask", 0, 4, 0);
		SetEntProp(client, Prop_Send, "m_bSpottedByMask", 0, 4, 1);
	}
	else if (team == TEAM_HUNTER && g_bHaunted[client])
	{
		int mask[2];
		for (int i = 1; i <= MaxClients && i <= 64; i++)
		{
			if (IsClientInGame(i) && GetClientTeam(i) == TEAM_GHOST)
			{
				mask[(i - 1) / 32] |= (1 << ((i - 1) % 32));
			}
		}
		SetEntProp(client, Prop_Send, "m_bSpotted", 1);
		SetEntProp(client, Prop_Send, "m_bSpottedByMask", mask[0], 4, 0);
		SetEntProp(client, Prop_Send, "m_bSpottedByMask", mask[1], 4, 1);
	}
}

/* ------------------------------------------------------------------ */
/* Glow through walls (only hunters can see it)                        */
/* ------------------------------------------------------------------ */

// Outline through walls, using the game's own Tactical Awareness Grenade effect:
// the real player model, so it shows exactly how they stand and move, and the
// game only draws it for the other team, so only hunters see the ghosts.
// (The old way laid a copy of the model over the ghost, which stood still in a
// default pose.)
void MakeGlow(int client)
{
	RemoveGlow(client);
	if (!IsClientInGame(client) || !IsPlayerAlive(client))
	{
		return;
	}
	SetEntPropFloat(client, Prop_Send, "m_flDetectedByEnemySensorTime", GetGameTime() + 9999.0);
	GhostReveal(client, true);
}

// While a ghost is revealed it is sent to every player, wherever they are,
// so its outline can be drawn through any number of walls.
void GhostReveal(int client, bool on)
{
	int flags = GetEdictFlags(client);
	if (on && !(flags & FL_EDICT_ALWAYS))
	{
		SetEdictFlags(client, flags | FL_EDICT_ALWAYS);
	}
	else if (!on && (flags & FL_EDICT_ALWAYS))
	{
		SetEdictFlags(client, flags & ~FL_EDICT_ALWAYS);
	}
}

void RemoveGlow(int client)
{
	if (client > 0 && client <= MaxClients && IsClientInGame(client))
	{
		GhostReveal(client, false);
		if (GetEntPropFloat(client, Prop_Send, "m_flDetectedByEnemySensorTime") != 0.0)
		{
			SetEntPropFloat(client, Prop_Send, "m_flDetectedByEnemySensorTime", 0.0);
		}
	}
	int ent = EntRefToEntIndex(g_iGlowRef[client]);   // left over from the old outline
	if (ent != INVALID_ENT_REFERENCE)
	{
		AcceptEntityInput(ent, "Kill");
	}
	g_iGlowRef[client] = INVALID_ENT_REFERENCE;
}
