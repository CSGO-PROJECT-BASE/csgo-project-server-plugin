/**
 * =============================================================================
 * Honour Duels — equipment.sp
 *
 * The weapons and armour players get, and what they may pick up.
 * =============================================================================
 */

// Gives a player the guns and armour of a duel.
void Equip(int client)
{
	int slot = g_iDuelOf[client];
	int side = g_iSideOf[client];
	int arena = g_iArena[slot];
	if (arena < 0 || arena >= g_iArenas)
	{
		return;
	}
	float pos[3], ang[3];
	for (int k = 0; k < 3; k++)
	{
		pos[k] = g_fArenaPos[arena][side][k];
		ang[k] = g_fArenaAng[arena][side][k];
	}
	TeleportEntity(client, pos, ang, view_as<float>({ 0.0, 0.0, 0.0 }));

	StripWeapons(client);
	GivePlayerItem(client, "weapon_knife");
	if (g_sSecondary[slot][0] != '\0')
	{
		GivePlayerItem(client, g_sSecondary[slot]);
	}
	if (g_sPrimary[slot][0] != '\0')
	{
		GivePlayerItem(client, g_sPrimary[slot]);
	}
	// Body armour only: no helmet, so a headshot is a headshot (2 Nov 2026).
	SetEntityHealth(client, 100);
	SetEntProp(client, Prop_Send, "m_ArmorValue", 100);
	SetEntProp(client, Prop_Send, "m_bHasHelmet", 0);
	SetEntProp(client, Prop_Send, "m_bHasHeavyArmor", 0);
	FreezePlayer(client, g_iState[slot] == STATE_COUNTDOWN || (g_iState[slot] == STATE_WAITING && g_fLeftAt[slot] > 0.0));
}

void StripWeapons(int client)
{
	for (int s = 0; s < 6; s++)
	{
		int weapon;
		while ((weapon = GetPlayerWeaponSlot(client, s)) != -1)
		{
			RemovePlayerItem(client, weapon);
			AcceptEntityInput(weapon, "Kill");
		}
	}
}

public Action Hook_WeaponCanUse(int client, int weapon)
{
	// No picking up guns from the floor (another arena's, or a dropped one).
	int slot = g_iDuelOf[client];
	if (slot == -1)
	{
		return Plugin_Handled;
	}
	char cls[40];
	GetEntityClassname(weapon, cls, sizeof(cls));
	// No grenades of any kind in a duel (2 Nov 2026).
	if (IsGrenade(cls))
	{
		return Plugin_Handled;
	}
	if (StrContains(cls, "knife") != -1 || StrContains(cls, "bayonet") != -1)
	{
		return Plugin_Continue;
	}
	if (StrEqual(cls, g_sPrimary[slot]) || StrEqual(cls, g_sSecondary[slot]))
	{
		return Plugin_Continue;
	}
	// The M4A1-S and the USP-S are given under their own names but report the base ones.
	if ((StrEqual(g_sPrimary[slot], "weapon_m4a1_silencer") && StrEqual(cls, "weapon_m4a1")) ||
		(StrEqual(g_sSecondary[slot], "weapon_usp_silencer") && StrEqual(cls, "weapon_hkp2000")))
	{
		return Plugin_Continue;
	}
	return Plugin_Handled;
}

bool IsGrenade(const char[] cls)
{
	return StrEqual(cls, "weapon_hegrenade") || StrEqual(cls, "weapon_flashbang") || StrEqual(cls, "weapon_smokegrenade") ||
		StrEqual(cls, "weapon_molotov") || StrEqual(cls, "weapon_incgrenade") || StrEqual(cls, "weapon_decoy") ||
		StrEqual(cls, "weapon_tagrenade") || StrEqual(cls, "weapon_snowball") || StrEqual(cls, "weapon_breachcharge") ||
		StrEqual(cls, "weapon_bumpmine");
}
