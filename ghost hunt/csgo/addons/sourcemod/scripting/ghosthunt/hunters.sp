/**
 * =============================================================================
 * Ghost Hunt — hunters.sp
 *
 * Hunters: endless spare ammo, and the camping check that gets them haunted.
 * =============================================================================
 */

void HunterTick(int client, float now)
{
	// Ammo: spare ammo never runs out, the mag still has to be reloaded
	for (int slot = 0; slot < 2; slot++)
	{
		int weapon = GetPlayerWeaponSlot(client, slot);
		if (weapon != -1 && HasEntProp(weapon, Prop_Send, "m_iPrimaryReserveAmmoCount"))
		{
			if (GetEntProp(weapon, Prop_Send, "m_iPrimaryReserveAmmoCount") < 200)
			{
				SetEntProp(weapon, Prop_Send, "m_iPrimaryReserveAmmoCount", 200);
			}
		}
	}

	if (!g_bRoundLive)
	{
		return;
	}

	float pos[3];
	GetClientAbsOrigin(client, pos);

	// Remember where hunters walk, so soul lanterns appear in real places
	if ((GetEntityFlags(client) & FL_ONGROUND) && !(GetEntityFlags(client) & FL_DUCKING)
		&& GetEntPropEnt(client, Prop_Send, "m_hGroundEntity") == 0)
	{
		g_fSamples[g_iSampleNext] = pos;
		g_iSampleNext = (g_iSampleNext + 1) % MAX_SAMPLES;
		if (g_iSampleCount < MAX_SAMPLES)
		{
			g_iSampleCount++;
		}
	}

	if (g_bStandoff)
	{
		return;
	}

	// Camping check, counted in whole seconds (the tick is twice a second)
	if (GetVectorDistance(pos, g_fAnchor[client]) > cvCampRadius.FloatValue)
	{
		g_fAnchor[client] = pos;
		g_iCampSeconds[client] = 0;
		if (g_bHaunted[client])
		{
			g_bHaunted[client] = false;
			PrintCenterText(client, "You got away. Keep moving.");
		}
		return;
	}

	g_iCampSeconds[client]++;
	int secs  = g_iCampSeconds[client] / 2;
	int warn  = cvCampWarn.IntValue;
	int grace = cvCampGrace.IntValue;

	if (secs >= warn && secs < warn + grace)
	{
		if (g_iCampSeconds[client] % 2 == 0)
		{
			PrintCenterText(client, "Keep moving! The ghosts will sense you in %d", warn + grace - secs);
		}
	}
	else if (secs >= warn + grace)
	{
		if (!g_bHaunted[client])
		{
			g_bHaunted[client] = true;
			g_fNextHauntSound[client] = 0.0;
			PrintToChat(client, "%sYou stayed still too long. \x02The ghosts can sense you.\x01 Move to shake them off.", PREFIX);
		}
		if (now >= g_fNextHauntSound[client])
		{
			EmitSoundToAll("*" ... SND ... "haunted.wav", client, SNDCHAN_AUTO, SNDLEVEL_SCREAMING);
			g_fNextHauntSound[client] = now + 6.0;   // the heartbeat lasts about 6 seconds
		}
		if (g_iCampSeconds[client] % 2 == 0 && cvCampDamage.IntValue > 0)
		{
			SDKHooks_TakeDamage(client, 0, 0, cvCampDamage.FloatValue, DMG_GENERIC);
		}
		PrintCenterText(client, "HAUNTED. Move!");
	}
}
