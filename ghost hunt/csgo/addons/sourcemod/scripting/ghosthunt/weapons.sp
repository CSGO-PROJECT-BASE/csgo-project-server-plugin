/**
 * =============================================================================
 * Ghost Hunt — weapons.sp
 *
 * Damage, and which weapons can be carried, bought and dropped.
 * =============================================================================
 */

// Goes through the player's weapon list once. The old way asked for "the weapon in
// slot N" until there was none left, but with two of the same grenade the game kept
// answering with the same one, so the loop never ended and the server froze.
void StripWeapons(int client)
{
	int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
	for (int i = 0; i < size; i++)
	{
		int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
		if (weapon > MaxClients && IsValidEntity(weapon))
		{
			RemovePlayerItem(client, weapon);
			AcceptEntityInput(weapon, "Kill");
		}
	}
	// Spare grenades are kept as a count, so clear those too
	int ammoSize = GetEntPropArraySize(client, Prop_Send, "m_iAmmo");
	for (int i = 0; i < ammoSize; i++)
	{
		SetEntProp(client, Prop_Send, "m_iAmmo", 0, _, i);
	}
}

/* ------------------------------------------------------------------ */
/* Damage, weapons and buying                                          */
/* ------------------------------------------------------------------ */

// Changes the damage: ghosts take less and hit once.
public Action Hook_TakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	if (!InPlay())
	{
		return Plugin_Continue;
	}
	if (attacker > 0 && attacker <= MaxClients && attacker != victim && IsClientInGame(attacker))
	{
		int at = GetClientTeam(attacker);
		if (at == GetClientTeam(victim))
		{
			return Plugin_Handled;   // no team damage
		}
		if (at == TEAM_GHOST)
		{
			g_fSolidUntil[attacker] = GetGameTime() + cvHitReveal.FloatValue;   // flash solid when they land a hit
			SetGhostAlpha(attacker, 255);
		}
	}
	return Plugin_Continue;
}

// Hunters may only have pistols and the SSG 08 (Scout)
bool IsHunterGun(const char[] name)
{
	char gun[64];
	strcopy(gun, sizeof(gun), name);
	ReplaceString(gun, sizeof(gun), "weapon_", "", false);
	static const char allowed[][] = {
		"glock", "hkp2000", "usp_silencer", "p250", "fiveseven", "tec9",
		"cz75a", "deagle", "revolver", "elite", "ssg08"
	};
	for (int i = 0; i < sizeof(allowed); i++)
	{
		if (StrEqual(gun, allowed[i], false))
		{
			return true;
		}
	}
	return false;
}

bool IsKnife(const char[] cls)
{
	return StrContains(cls, "knife", false) != -1 || StrContains(cls, "bayonet", false) != -1;
}

public Action Hook_WeaponCanUse(int client, int weapon)
{
	if (!InPlay())
	{
		return Plugin_Continue;
	}
	char cls[64];
	GetEntityClassname(weapon, cls, sizeof(cls));
	if (GetClientTeam(client) == TEAM_GHOST)
	{
		return IsKnife(cls) ? Plugin_Continue : Plugin_Handled;
	}
	if (!IsKnife(cls) && !IsHunterGun(cls))
	{
		return Plugin_Handled;   // hunters only carry pistols and the Scout
	}
	return Plugin_Continue;
}

// Only lets players buy what is allowed.
public Action CS_OnBuyCommand(int client, const char[] weapon)
{
	if (!InPlay())
	{
		return Plugin_Continue;
	}
	if (GetClientTeam(client) == TEAM_GHOST)
	{
		return Plugin_Handled;
	}
	// Armour is free anyway, so let that through
	if (StrContains(weapon, "vest", false) != -1 || StrContains(weapon, "kevlar", false) != -1
		|| StrContains(weapon, "assaultsuit", false) != -1)
	{
		return Plugin_Continue;
	}
	if (!IsHunterGun(weapon))
	{
		PrintToChat(client, "%sHunters can only buy pistols and the SSG 08 (Scout).", PREFIX);
		return Plugin_Handled;
	}
	return Plugin_Continue;
}

public Action Cmd_Drop(int client, const char[] command, int argc)
{
	if (InPlay() && client > 0 && IsClientInGame(client) && GetClientTeam(client) == TEAM_GHOST)
	{
		return Plugin_Handled;
	}
	return Plugin_Continue;
}
