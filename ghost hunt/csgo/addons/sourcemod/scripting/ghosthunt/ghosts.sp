/**
 * =============================================================================
 * Ghost Hunt — ghosts.sp
 *
 * What makes a ghost a ghost: speed, see-through, no shadow, knife only, silent
 * footsteps, bunny hop and the ghostly sounds.
 * =============================================================================
 */

void MakeGhost(int client)
{
	StripWeapons(client);
	// GivePlayerItem already puts the knife in their hand. Equipping it a second
	// time lists it twice on the player, and the game then freezes at the next
	// respawn trying to swap that knife out (Watchdog timer exceeded).
	GivePlayerItem(client, "weapon_knife");

	SetEntityHealth(client, cvGhostHealth.IntValue);
	SetEntProp(client, Prop_Send, "m_ArmorValue", 0);
	SetEntProp(client, Prop_Send, "m_bHasHelmet", 0);
	SetEntProp(client, Prop_Send, "m_iAccount", 0);
	SetEntProp(client, Prop_Send, "m_bHasNightVision", 1);
	SetEntPropFloat(client, Prop_Send, "m_flLaggedMovementValue", cvGhostSpeed.FloatValue);
	SetEntityGravity(client, cvGhostGravity.FloatValue);

	g_fSolidUntil[client]  = 0.0;
	g_fRevealUntil[client] = 0.0;
	g_bHaunted[client]     = false;
	g_fNextGhostSound[client] = GetGameTime() + GetRandomFloat(2.0, cvSoundMax.FloatValue);
	SetGhostAlpha(client, cvAlpha.IntValue);
	SetGhostShadow(client, true);
}

void MakeNormal(int client)
{
	SetEntPropFloat(client, Prop_Send, "m_flLaggedMovementValue", 1.0);
	SetEntityGravity(client, 1.0);
	SetGhostAlpha(client, 255);
	SetGhostShadow(client, false);
	RemoveGlow(client);
}

// Ghosts cast no shadow. Applied to the player and everything they hold.
void SetGhostShadow(int client, bool ghost)
{
	SetNoShadow(client, ghost);
	int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
	for (int i = 0; i < size; i++)
	{
		int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
		if (weapon > 0 && IsValidEntity(weapon))
		{
			SetNoShadow(weapon, ghost);
		}
	}
}

void SetNoShadow(int entity, bool on)
{
	int effects = GetEntProp(entity, Prop_Send, "m_fEffects");
	int want = on ? (effects | EF_NOSHADOW) : (effects & ~EF_NOSHADOW);
	if (want != effects)
	{
		SetEntProp(entity, Prop_Send, "m_fEffects", want);
	}
}

// Sets how see-through a player and everything they hold is
void SetGhostAlpha(int client, int alpha)
{
	SetAlpha(client, alpha);
	int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
	for (int i = 0; i < size; i++)
	{
		int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
		if (weapon > 0 && IsValidEntity(weapon))
		{
			SetAlpha(weapon, alpha);
		}
	}
}

void SetAlpha(int entity, int alpha)
{
	if (alpha >= 255)
	{
		SetEntityRenderMode(entity, RENDER_NORMAL);
		SetEntityRenderColor(entity, 255, 255, 255, 255);
	}
	else
	{
		SetEntityRenderMode(entity, RENDER_TRANSCOLOR);
		SetEntityRenderColor(entity, 255, 255, 255, alpha);
	}
}

public void Hook_WeaponEquipPost(int client, int weapon)
{
	if (InPlay() && GetClientTeam(client) == TEAM_GHOST)
	{
		SetAlpha(weapon, cvAlpha.IntValue);
	}
}

/* ------------------------------------------------------------------ */
/* Ghost footsteps are silent                                          */
/* ------------------------------------------------------------------ */

public Action Hook_Sound(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH],
	int &entity, int &channel, float &volume, int &level, int &pitch, int &flags,
	char soundEntry[PLATFORM_MAX_PATH], int &seed)
{
	if (!InPlay() || entity < 1 || entity > MaxClients || !IsGhost(entity))
	{
		return Plugin_Continue;
	}
	if (StrContains(sample, "footstep", false) != -1 || StrContains(soundEntry, "footstep", false) != -1
		|| StrContains(sample, "/land", false) != -1 || StrContains(soundEntry, ".land", false) != -1
		|| StrContains(soundEntry, "step", false) != -1 || StrContains(sample, "jump", false) != -1)
	{
		return Plugin_Stop;
	}
	return Plugin_Continue;
}

// Auto bunny hop for ghosts only: holding jump jumps again the moment they land,
// and their stamina is kept empty so landing does not slow them down.
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
	if (!g_bActive || !cvAutoBhop.BoolValue || !IsPlayerAlive(client) || GetClientTeam(client) != TEAM_GHOST || !InPlay())
	{
		return Plugin_Continue;
	}
	SetEntPropFloat(client, Prop_Send, "m_flStamina", 0.0);
	if ((buttons & IN_JUMP)
		&& !(GetEntityFlags(client) & FL_ONGROUND)
		&& GetEntityMoveType(client) != MOVETYPE_LADDER
		&& GetEntProp(client, Prop_Data, "m_nWaterLevel") <= 1)
	{
		buttons &= ~IN_JUMP;
		return Plugin_Changed;
	}
	return Plugin_Continue;
}

// Ghosts only ever hold a knife. Checked twice a second rather than inside the
// game's pickup code.
void KeepKnifeOnly(int client)
{
	bool hasKnife = false;
	int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
	for (int i = 0; i < size; i++)
	{
		int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
		if (weapon <= MaxClients || !IsValidEntity(weapon))
		{
			continue;
		}
		char cls[64];
		GetEntityClassname(weapon, cls, sizeof(cls));
		if (IsKnife(cls))
		{
			hasKnife = true;
			continue;
		}
		RemovePlayerItem(client, weapon);
		AcceptEntityInput(weapon, "Kill");
	}
	if (!hasKnife)
	{
		GivePlayerItem(client, "weapon_knife");
	}
}

bool HasKnife(int client)
{
	int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
	for (int i = 0; i < size; i++)
	{
		int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
		if (weapon <= MaxClients || !IsValidEntity(weapon))
		{
			continue;
		}
		char cls[64];
		GetEntityClassname(weapon, cls, sizeof(cls));
		if (IsKnife(cls))
		{
			return true;
		}
	}
	return false;
}

void GhostTick(int client, float now)
{
	KeepKnifeOnly(client);

	// See-through level: solid for a moment after a hit or while revealed
	bool solid = (now < g_fSolidUntil[client]) || (now < g_fRevealUntil[client]);
	SetGhostAlpha(client, solid ? 255 : cvAlpha.IntValue);
	SetGhostShadow(client, true);

	if (g_fRevealUntil[client] > 0.0 && now >= g_fRevealUntil[client])
	{
		g_fRevealUntil[client] = 0.0;
		RemoveGlow(client);
	}

	// Random ghostly sounds, more often in Witching Hour
	if (now >= g_fNextGhostSound[client])
	{
		char path[PLATFORM_MAX_PATH];
		FormatEx(path, sizeof(path), "*%s%s", SND, g_sGhostSounds[GetRandomInt(0, sizeof(g_sGhostSounds) - 1)]);
		EmitSoundToAll(path, client, SNDCHAN_AUTO, SNDLEVEL_MINIBIKE, _, 1.0, GetRandomInt(85, 115));

		float lo = cvSoundMin.FloatValue, hi = cvSoundMax.FloatValue;
		if (hi < lo)
		{
			hi = lo;
		}
		float wait = GetRandomFloat(lo, hi);
		if (g_bWitching)
		{
			wait *= 0.6;
		}
		g_fNextGhostSound[client] = now + wait;
	}
}
