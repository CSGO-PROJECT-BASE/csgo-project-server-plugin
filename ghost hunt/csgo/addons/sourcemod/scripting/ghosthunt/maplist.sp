/**
 * =============================================================================
 * Ghost Hunt — maplist.sp
 *
 * The Ghost Hunt map list, and whether the mode is on for this map.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Map list                                                            */
/* ------------------------------------------------------------------ */

// Reads the list of maps.
void LoadMapList()
{
	g_hMaps.Clear();
	g_hFeelMaps.Clear();

	char file[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, file, sizeof(file), "configs/csgo_project/ghosthunt_maps.txt");
	File f = OpenFile(file, "r");
	if (f == null)
	{
		LogMessage("Ghost Hunt: no map list at %s", file);
		return;
	}

	char line[PLATFORM_MAX_PATH];
	char parts[2][PLATFORM_MAX_PATH];
	while (f.ReadLine(line, sizeof(line)))
	{
		TrimString(line);
		if (line[0] == '\0' || (line[0] == '/' && line[1] == '/'))
		{
			continue;
		}
		ReplaceString(line, sizeof(line), "\t", " ");
		int n = ExplodeString(line, " ", parts, 2, PLATFORM_MAX_PATH);
		TrimString(parts[0]);
		StringToLower(parts[0]);
		if (parts[0][0] == '\0')
		{
			continue;
		}
		g_hMaps.PushString(parts[0]);
		if (n > 1)
		{
			TrimString(parts[1]);
			if (StrEqual(parts[1], "feel", false))
			{
				g_hFeelMaps.PushString(parts[0]);
			}
		}
	}
	delete f;
}

void CurrentMapName(char[] out, int len)
{
	char map[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	int slash = FindCharInString(map, '/', true);
	strcopy(out, len, map[slash + 1]);   // workshop/123/name -> name
	StringToLower(out);
}

void DecideActive()
{
	char map[PLATFORM_MAX_PATH];
	CurrentMapName(map, sizeof(map));

	int mode = cvEnable.IntValue;
	g_bFeelMap = (g_hFeelMaps.FindString(map) != -1);
	g_bActive  = (mode == 1) || (mode == 2 && g_hMaps.FindString(map) != -1);

	if (g_bActive)
	{
		LogMessage("Ghost Hunt is on for %s%s", map, g_bFeelMap ? " (Halloween look)" : "");
	}
}

void StringToLower(char[] s)
{
	for (int i = 0; s[i] != '\0'; i++)
	{
		s[i] = CharToLower(s[i]);
	}
}
