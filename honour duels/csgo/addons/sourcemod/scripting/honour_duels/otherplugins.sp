/**
 * =============================================================================
 * Honour Duels — otherplugins.sp
 *
 * Switching the match plugin and Ghost Hunt off while duels are on, and back on.
 * =============================================================================
 */

// The CS:GO Project match plugin's ready up and knife round would break
// the duels, so it is switched off on this server if it is there.
void SwitchOtherPluginsOff()
{
	if (FindPluginByFile("csgo_project.smx") != null)
	{
		ServerCommand("sm plugins unload csgo_project.smx");
	}
	if (FindPluginByFile("csgo_project_ghosthunt.smx") != null)
	{
		ServerCommand("sm plugins unload csgo_project_ghosthunt.smx");
	}
}

public Action Timer_SwitchOtherPluginsOff(Handle timer)
{
	if (cvEnable.BoolValue)
	{
		SwitchOtherPluginsOff();
		SetServerName();
	}
	return Plugin_Stop;
}

// Switches the match plugin (and Ghost Hunt) back on if it is in this
// server's plugins folder but not running. A plugin moved to
// plugins/disabled is left alone.
void SwitchOtherPluginsBackOn(const char[] why)
{
	LoadIfSwitchedOff("csgo_project.smx", why);
	LoadIfSwitchedOff("csgo_project_ghosthunt.smx", why);
}

void LoadIfSwitchedOff(const char[] file, const char[] why)
{
	if (FindPluginByFile(file) != null)
	{
		return;
	}
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), "plugins/%s", file);
	if (!FileExists(path))
	{
		return;
	}
	LogMessage("Honour duels %s: switching %s back on.", why, file);
	ServerCommand("sm plugins load %s", file);
}
