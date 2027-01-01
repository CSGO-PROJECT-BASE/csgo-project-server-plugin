/**
 * =============================================================================
 * Ghost Hunt — mainplugin.sp
 *
 * Switching the main CS:GO Project plugin off on Ghost Hunt maps, and back on.
 * =============================================================================
 */

void StopMainPlugin()
{
	if (FindPluginByFile("csgo_project.smx") != null)
	{
		LogMessage("Ghost Hunt: switching the main CS:GO Project plugin off for this map");
		ServerCommand("sm plugins unload csgo_project.smx");
	}
}

public Action Timer_StopMainPlugin(Handle timer)
{
	if (g_bActive && cvStopMain.BoolValue)
	{
		StopMainPlugin();
	}
	return Plugin_Stop;
}

/**
 * Switches the main CS:GO Project plugin back on if it is in this
 * server's plugins folder but not running. Left alone while the Honour Duels
 * plugin is running with hd_enable 1, because that one keeps it off.
 */
void StartMainPlugin(const char[] why)
{
	if (FindPluginByFile("csgo_project.smx") != null)
	{
		return;
	}
	if (FindPluginByFile("honour_duels.smx") != null)
	{
		ConVar duels = FindConVar("hd_enable");
		if (duels == null || duels.BoolValue)
		{
			return;
		}
	}
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), "plugins/csgo_project.smx");
	if (!FileExists(path))
	{
		return;
	}
	LogMessage("Ghost Hunt: switching the main CS:GO Project plugin back on (%s)", why);
	ServerCommand("sm plugins load csgo_project.smx");
}
