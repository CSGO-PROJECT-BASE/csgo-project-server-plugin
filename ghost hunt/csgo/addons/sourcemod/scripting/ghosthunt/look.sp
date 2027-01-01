/**
 * =============================================================================
 * Ghost Hunt — look.sp
 *
 * The Halloween look: darker light, colour and fog.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Halloween look: darker light and fog                                */
/* ------------------------------------------------------------------ */

// The maps are darkened with a tonemap controller, the same thing that makes
// your eyes adjust going from inside to outside. The old way (changing the map's
// light style) does not work on these maps: nothing gets darker until a bullet
// hits a wall or floor, and then that patch turns black and blue.
int MakeToneEntity()
{
	int ent = CreateEntityByName("env_tonemap_controller");
	if (ent == -1)
	{
		return INVALID_ENT_REFERENCE;
	}
	DispatchSpawn(ent);
	return EntIndexToEntRef(ent);
}

void SetToneLevel(int ref, float level)
{
	int ent = EntRefToEntIndex(ref);
	if (ent == INVALID_ENT_REFERENCE)
	{
		return;
	}
	SetVariantFloat(level);
	AcceptEntityInput(ent, "SetAutoExposureMin");
	SetVariantFloat(level);
	AcceptEntityInput(ent, "SetAutoExposureMax");
	// Change straight away rather than slowly, and cut the glow on bright spots
	SetVariantFloat(10.0);
	AcceptEntityInput(ent, "SetTonemapRate");
	SetVariantFloat(level < 0.5 ? 0.1 : 0.5);
	AcceptEntityInput(ent, "SetBloomScale");
}

int MakeColourEntity(const char[] file)
{
	int ent = CreateEntityByName("color_correction");
	if (ent == -1)
	{
		return INVALID_ENT_REFERENCE;
	}
	DispatchKeyValue(ent, "filename", file);
	DispatchKeyValue(ent, "maxweight", "1.0");
	DispatchKeyValue(ent, "minfalloff", "-1");   // everywhere on the map
	DispatchKeyValue(ent, "maxfalloff", "-1");
	DispatchKeyValue(ent, "fadeInDuration", "0");
	DispatchKeyValue(ent, "fadeOutDuration", "0");
	DispatchKeyValue(ent, "spawnflags", "1");    // master
	DispatchKeyValue(ent, "StartDisabled", "1");
	DispatchSpawn(ent);
	return EntIndexToEntRef(ent);
}

void SetColourOn(int ref, bool on)
{
	int ent = EntRefToEntIndex(ref);
	if (ent != INVALID_ENT_REFERENCE)
	{
		AcceptEntityInput(ent, on ? "Enable" : "Disable");
	}
}

// Makes the map dark.
void SetMapLight()
{
	if (EntRefToEntIndex(g_iCCFeel) == INVALID_ENT_REFERENCE)
	{
		g_iCCFeel = MakeColourEntity(CC_FEEL);
	}
	if (EntRefToEntIndex(g_iCCWitch) == INVALID_ENT_REFERENCE)
	{
		g_iCCWitch = MakeColourEntity(CC_WITCH);
	}
	bool witch = InPlay() && g_bWitching;
	bool feel  = !witch && g_bActive && g_bFeelMap;
	SetColourOn(g_iCCWitch, witch);
	SetColourOn(g_iCCFeel, feel);

	if (EntRefToEntIndex(g_iToneFeel) == INVALID_ENT_REFERENCE)
	{
		g_iToneFeel = MakeToneEntity();
	}
	if (EntRefToEntIndex(g_iToneWitch) == INVALID_ENT_REFERENCE)
	{
		g_iToneWitch = MakeToneEntity();
	}
	SetToneLevel(g_iToneFeel, cvBrightFeel.FloatValue);
	SetToneLevel(g_iToneWitch, cvBrightWitching.FloatValue);
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			ApplyTone(i);
		}
	}
}

// Sets the colours a player sees.
void ApplyTone(int client)
{
	int tone = INVALID_ENT_REFERENCE;
	if (InPlay() && g_bWitching)
	{
		tone = EntRefToEntIndex(g_iToneWitch);
	}
	else if (g_bActive && g_bFeelMap)
	{
		tone = EntRefToEntIndex(g_iToneFeel);
	}
	// Nothing set means the map's own lighting
	SetOurHandle(client, "m_hTonemapController", tone, g_iToneFeel, g_iToneWitch);

	int cc = INVALID_ENT_REFERENCE;
	if (InPlay() && g_bWitching)
	{
		cc = EntRefToEntIndex(g_iCCWitch);
	}
	else if (g_bActive && g_bFeelMap)
	{
		cc = EntRefToEntIndex(g_iCCFeel);
	}
	SetOurHandle(client, "m_hColorCorrectionCtrl", cc, g_iCCFeel, g_iCCWitch);
}

// Puts one of our controllers on the player. When none of ours is wanted, the
// map's own is left alone, and only taken off if it is still one of ours.
void SetOurHandle(int client, const char[] prop, int ent, int ourA, int ourB)
{
	if (!HasEntProp(client, Prop_Send, prop))
	{
		return;
	}
	if (ent != INVALID_ENT_REFERENCE)
	{
		SetHandle(client, prop, ent);
		return;
	}
	int current = GetEntPropEnt(client, Prop_Send, prop);
	if (current > 0 && (current == EntRefToEntIndex(ourA) || current == EntRefToEntIndex(ourB)))
	{
		SetEntPropEnt(client, Prop_Send, prop, -1);
	}
}

// Only writes when it changed, so it can run every frame without extra traffic
void SetHandle(int client, const char[] prop, int ent)
{
	if (!HasEntProp(client, Prop_Send, prop))
	{
		return;
	}
	int want = (ent == INVALID_ENT_REFERENCE) ? -1 : ent;
	if (GetEntPropEnt(client, Prop_Send, prop) != want)
	{
		SetEntPropEnt(client, Prop_Send, prop, want);
	}
}

int MakeFogEntity(const char[] start, const char[] end, const char[] density, const char[] colour)
{
	int ent = CreateEntityByName("env_fog_controller");
	if (ent == -1)
	{
		return INVALID_ENT_REFERENCE;
	}
	DispatchKeyValue(ent, "fogenable", "1");
	DispatchKeyValue(ent, "fogblend", "0");
	DispatchKeyValue(ent, "fogcolor", colour);
	DispatchKeyValue(ent, "fogcolor2", colour);
	DispatchKeyValue(ent, "fogstart", start);
	DispatchKeyValue(ent, "fogend", end);
	DispatchKeyValue(ent, "fogmaxdensity", density);
	DispatchKeyValue(ent, "farz", "-1");
	DispatchSpawn(ent);
	AcceptEntityInput(ent, "TurnOn");
	return EntIndexToEntRef(ent);
}

void MakeFog()
{
	if (!cvFog.BoolValue)
	{
		return;
	}
	if (EntRefToEntIndex(g_iFogFeel) == INVALID_ENT_REFERENCE)
	{
		g_iFogFeel = MakeFogEntity("50", "1400", "0.75", "22 17 32");
	}
	if (EntRefToEntIndex(g_iFogWitch) == INVALID_ENT_REFERENCE)
	{
		// Thick, starts right at the player, nearly black purple
		g_iFogWitch = MakeFogEntity("0", "350", "0.95", "16 12 24");
	}
}

// Sets the fog a player sees.
void ApplyFog(int client)
{
	if (!IsClientInGame(client))
	{
		return;
	}
	ApplyTone(client);
	if (!cvFog.BoolValue)
	{
		return;
	}
	int fog = INVALID_ENT_REFERENCE;
	if (InPlay() && g_bWitching)
	{
		fog = EntRefToEntIndex(g_iFogWitch);
	}
	else if (g_bActive && g_bFeelMap)
	{
		fog = EntRefToEntIndex(g_iFogFeel);
	}
	if (fog == INVALID_ENT_REFERENCE)
	{
		// The map's own fog: only put back if one of ours is still on
		int current = GetEntPropEnt(client, Prop_Send, "m_PlayerFog.m_hCtrl");
		if (current > 0 && (current == EntRefToEntIndex(g_iFogFeel) || current == EntRefToEntIndex(g_iFogWitch)))
		{
			SetHandle(client, "m_PlayerFog.m_hCtrl", EntRefToEntIndex(g_iMapFog));
		}
		return;
	}
	SetHandle(client, "m_PlayerFog.m_hCtrl", fog);
}
