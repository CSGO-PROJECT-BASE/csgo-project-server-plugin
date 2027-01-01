# CS:GO Project server plugin

CS:GO Project is CS:GO as if it had never stopped being worked on: our own launcher with matchmaking, our own game coordinator, a server plugin, a Discord bot and a website.

This part runs on the game servers, as a SourceMod plugin. It loads a match from the host, runs the warm-up, ready up, knife round, pauses, surrender, coaching and chat, records the match, hands out the drops and sends the result back. Two smaller plugins are here too:

- **Honour Duels** (`honour duels`): one against one duels on arena maps, up to five at once
- **Ghost Hunt** (`ghost hunt`): a hide and seek mode for Halloween

**New to the code? Start with CODE GUIDE.md.** It says how this part is built up, where to change the common things, and what every file does.

## Thank you

Whether you played one match with us or hundreds, thank you. We wanted to make CS:GO as if it had never stopped being worked on. For a few months, with you lot, we got to find out what that looks like.

- **Everyone who played.** You gave your evenings to a game that was still being built, and you told us what was broken.
- **Our staff, past and present.** You answered the tickets, read the appeals, tested things late at night, and got very little for it.
- **BreeL**, for making a video about us when nobody had asked and nobody had paid. Those were the busiest days we ever had. Спасибо, BreeL!
- **Everyone who donated.** You helped cover the costs and kept the servers on for everybody else.
- **The people whose work this stands on.** They are named further down this page.

If we ever let you down or upset you, sorry.

## If you use any of this code

This part is built on [get5](https://github.com/splewis/get5) by Sean Lewis (splewis), which has the GNU General Public License, version 3. That licence covers this whole part, so you may use, change and share it under the rules in the LICENSE file, and we are not allowed to add rules of our own to it.

So here we can only ask, and we hope you will do it:

**1. Say where it came from.** Please have a section in your app, your game or your website, which says that it was used from [our GitHub](https://github.com/CSGO-PROJECT-BASE) and thanks Eibson and Diah for it. For example:

> Parts of this project come from the CS:GO Project GitHub. Thank you to Eibson and Diah.

**2. One percent for veterans.** If you receive payments or donations, please give 1% of the income that uses our code to any UK veterans charity.

In all our other parts these two are rules, not a request.

## What you need

- A CS:GO dedicated server with MetaMod and SourceMod 1.12
- The [SteamWorks extension](https://github.com/KyleSanderson/SteamWorks) for SourceMod

## Building it and setting it up

1. Unpack the SourceMod 1.12 Windows package into this folder, then double-click `Compile.cmd`.
2. Copy the `addons` and `cfg` folders from `csgo-project` into your server's `csgo` folder.
3. Put your admins in `configs/admins.cfg` and `configs/csgo_project/moderators.cfg`.
4. Set `csgop_remote_log_url` in the server settings files to your host's address.

SETTINGS.md lists every setting and command. The two smaller plugins compile the same way.

`tools/demo-share.py` hands match recordings out to the launcher from the game server. `tools/cs_watch_anon.py` makes a copy of a recording with every name taken out, for players who review reported matches.

## Other people's work in here

- [get5](https://github.com/splewis/get5) by **Sean Lewis (splewis)**, which the match plugin is built on (GNU General Public License, version 3)
- [SteamWorks](https://github.com/KyleSanderson/SteamWorks) by Kyle Sanderson, for the include file

## What is not in here

- **Valve's files.** You need your own copy of CS:GO from Steam. No game files, maps, models, sounds or pictures from Valve are included.
- **Settings and passwords.** Everything that belonged to our own servers was taken out. Where you see `example.com`, `127.0.0.1`, `YOUR_SERVER_ID` or a number such as `100000000000000001`, put your own in.
- **Our pictures.** The logos and screenshots are plain placeholders with the same names and sizes. Swap in your own.
- **Some of our features.** A few things we worked hard on are held back. In this part that means the anti-cheat and the bots that stand in for a player who has left.

We are not looking after this code any more, so there is no support and there will be no updates.

## The other parts

Each part is its own project. Put them next to each other in one folder, with these names, because some of them look for each other.

| Part | What it is |
|---|---|
| [csgo-project](https://github.com/CSGO-PROJECT-BASE/csgo-project) | The front page |
| [csgo-project-launcher](https://github.com/CSGO-PROJECT-BASE/csgo-project-launcher) | The app players open, and the host program that runs the community |
| [csgo-project-gc](https://github.com/CSGO-PROJECT-BASE/csgo-project-gc) | The game coordinator: items, cases, skins, stickers, charms and most of the changes inside the game |
| [csgo-project-game-files](https://github.com/CSGO-PROJECT-BASE/csgo-project-game-files) | Our changes to the game folder: the menus, what each DLL does, and what we found out |
| [csgo-project-server-plugin](https://github.com/CSGO-PROJECT-BASE/csgo-project-server-plugin) | The game server plugin, with Honour Duels and Ghost Hunt |
| [csgo-project-website](https://github.com/CSGO-PROJECT-BASE/csgo-project-website) | The website |
| [csgo-project-discord-bot](https://github.com/CSGO-PROJECT-BASE/csgo-project-discord-bot) | The Discord bot |
| [csgo-project-installer](https://github.com/CSGO-PROJECT-BASE/csgo-project-installer) | The installer and updater |
| [csgo-project-manifest-builder](https://github.com/CSGO-PROJECT-BASE/csgo-project-manifest-builder) | The tool that puts a new update out |
| [csgo-project-rank-helper](https://github.com/CSGO-PROJECT-BASE/csgo-project-rank-helper) | The helper that reads a player's Premier rank for the Discord bot |
| [csgo-project-recording-reader](https://github.com/CSGO-PROJECT-BASE/csgo-project-recording-reader) | The tool that reads match recordings for the stats, clips and replays |

