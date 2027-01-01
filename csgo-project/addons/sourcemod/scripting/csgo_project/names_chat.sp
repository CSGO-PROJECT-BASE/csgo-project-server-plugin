/**
 * =============================================================================
 * CS:GO Project — names_chat.sp
 *
 * Names in chat: the rank in its colour in front of a player's chat lines, and
 * hiding the repeated "changed name" lines. The forced names themselves are in
 * names.sp.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Chat: the rank in its ladder colour
// ---------------------------------------------------------------------------

/**
 * The chat colour byte for a rank tier: the closest the CS:GO chat palette
 * gets to the launcher's .rank-tier--* colours (ui/src/styles/tokens.css --
 * Star amber, A/B blues, C grey, D purple, E muted).
 */
void Names_RankChatColor(const char[] rank, char[] color, int maxlen) {
  if (StrEqual(rank, "Star", false)) {
    strcopy(color, maxlen, "\x10");   // gold
    return;
  }
  switch (CharToLower(rank[0])) {
    case 'a': strcopy(color, maxlen, "\x0B");  // blue
    case 'b': strcopy(color, maxlen, "\x0C");  // dark blue
    case 'c': strcopy(color, maxlen, "\x08");  // grey
    case 'd': strcopy(color, maxlen, "\x0E");  // orchid (purple)
    default:  strcopy(color, maxlen, "\x0D");  // blue-grey
  }
}

/**
 * What the engine prints in front of a chat line for each Cstrike_Chat_*
 * token (csgo_english.txt). Unknown tokens are left to the engine.
 */
bool Names_ChatPrefixFor(const char[] msgName, char[] prefix, int maxlen, bool &allChat, bool &hasLocation) {
  allChat = false;
  hasLocation = false;
  if (StrEqual(msgName, "Cstrike_Chat_All")) {
    prefix[0] = '\0';
    allChat = true;
  } else if (StrEqual(msgName, "Cstrike_Chat_AllDead")) {
    strcopy(prefix, maxlen, "*DEAD* ");
    allChat = true;
  } else if (StrEqual(msgName, "Cstrike_Chat_AllSpec")) {
    strcopy(prefix, maxlen, "*SPEC* ");
    allChat = true;
  } else if (StrEqual(msgName, "Cstrike_Chat_CT")) {
    strcopy(prefix, maxlen, "(Counter-Terrorist) ");
  } else if (StrEqual(msgName, "Cstrike_Chat_T")) {
    strcopy(prefix, maxlen, "(Terrorist) ");
  } else if (StrEqual(msgName, "Cstrike_Chat_CT_Dead")) {
    strcopy(prefix, maxlen, "*DEAD*(Counter-Terrorist) ");
  } else if (StrEqual(msgName, "Cstrike_Chat_T_Dead")) {
    strcopy(prefix, maxlen, "*DEAD*(Terrorist) ");
  } else if (StrEqual(msgName, "Cstrike_Chat_CT_Loc")) {
    strcopy(prefix, maxlen, "(Counter-Terrorist) ");
    hasLocation = true;
  } else if (StrEqual(msgName, "Cstrike_Chat_T_Loc")) {
    strcopy(prefix, maxlen, "(Terrorist) ");
    hasLocation = true;
  } else if (StrEqual(msgName, "Cstrike_Chat_Spec")) {
    strcopy(prefix, maxlen, "(Spectator) ");
  } else {
    return false;
  }
  return true;
}

/**
 * "#Cstrike_Name_Change" (params: old name, new name) for a forced player:
 * the first rename to the forced name is shown, every later one is blocked.
 * Returns Plugin_Continue for any other message.
 */
Action Names_FilterNameChangeLine(Protobuf msg, int author) {
  if (g_NameQuiet) {
    return Plugin_Handled;  // a launcher name change in the middle of a match (names_rename.sp)
  }
  if (msg.GetRepeatedFieldCount("params") < 2) {
    return Plugin_Continue;
  }
  char oldName[MAX_NAME_LENGTH], newName[MAX_NAME_LENGTH];
  msg.ReadString("params", oldName, sizeof(oldName), 0);
  msg.ReadString("params", newName, sizeof(newName), 1);

  char wanted[MAX_NAME_LENGTH];
  if (!Names_IsForcedPlayer(author, wanted, sizeof(wanted))) {
    // ent_idx should be the player; if not, find them by either name.
    author = 0;
    for (int i = 1; i <= MaxClients; i++) {
      if (Names_IsForcedPlayer(i, wanted, sizeof(wanted)) &&
          (StrEqual(wanted, newName) || StrEqual(wanted, oldName))) {
        author = i;
        break;
      }
    }
    if (author == 0) {
      return Plugin_Continue;  // not a forced player: their own rename, shown as normal
    }
  }

  // Shown only while the plugin is making this player's FIRST rename of the
  // match (6 Oct 2026). It used to be "the first line, plus any other line in
  // the same server tick", because one line can go out in several parts to
  // different players. But the rename loop made dozens of renames in one
  // tick, and every one of them counted as "the same tick", so the chat got
  // 5 to 10 lines a player. Now it is tied to the one rename itself.
  if (StrEqual(newName, wanted) && author >= 1 && author <= MaxClients && g_NameAnnounce[author]) {
    return Plugin_Continue;
  }
  return Plugin_Handled;
}

// Runs for every chat line: shows the player's right name and rank.
public Action UserMsg_SayText2(UserMsg msg_id, Protobuf msg, const int[] players, int playersNum,
                               bool reliable, bool init) {
  if (g_GameState == ContState_None) {
    return Plugin_Continue;
  }
  char msgName[64];
  msg.ReadString("msg_name", msgName, sizeof(msgName));
  if (StrEqual(msgName, "#Cstrike_Name_Change")) {
    return Names_FilterNameChangeLine(msg, msg.ReadInt("ent_idx"));
  }
  if (!g_RankChatColorsCvar.BoolValue) {
    return Plugin_Continue;
  }
  int author = msg.ReadInt("ent_idx");
  if (author < 1 || author > MaxClients || !IsAuthedPlayer(author)) {
    return Plugin_Continue;
  }
  char prefix[40];
  bool allChat, hasLocation;
  if (!Names_ChatPrefixFor(msgName, prefix, sizeof(prefix), allChat, hasLocation)) {
    return Plugin_Continue;  // not a player chat line (plugin output, radio, ...)
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(author, auth, sizeof(auth))) {
    return Plugin_Continue;
  }
  char username[MAX_NAME_LENGTH], rank[RANK_LENGTH];
  if (!Names_GetLauncherName(auth, username, sizeof(username)) ||
      !Names_GetRank(auth, rank, sizeof(rank))) {
    return Plugin_Continue;  // nothing to colour; the engine's line is fine
  }

  int paramCount = msg.GetRepeatedFieldCount("params");
  if (paramCount < 2) {
    return Plugin_Continue;  // not the "<name>, <text>[, <location>]" shape
  }
  char text[256];
  msg.ReadString("params", text, sizeof(text), 1);
  char location[64];
  location[0] = '\0';
  if (hasLocation && paramCount > 2) {
    msg.ReadString("params", location, sizeof(location), 2);
  }
  char rankColor[4];
  Names_RankChatColor(rank, rankColor, sizeof(rankColor));

  // 22 Dec 2026: everything here goes into the pattern part of the line,
  // which each player's game reads for colour codes and %s1 style slots.
  // The player's text (and, to be safe, the name, rank and place) is made
  // safe first (chatsafe.sp): no colour codes, no slots, no broken or
  // line-splitting characters, never cut in half.
  char safeText[256], safeName[MAX_NAME_LENGTH], safeRank[RANK_LENGTH], safeLocation[64];
  ChatSafe_Text(text, safeText, sizeof(safeText));
  ChatSafe_Text(username, safeName, sizeof(safeName));
  ChatSafe_Text(rank, safeRank, sizeof(safeRank));
  ChatSafe_Text(location, safeLocation, sizeof(safeLocation));

  // "\x03" is the sender's team colour when ent_idx is set, which is what
  // the engine would have drawn the name in. The leading space keeps the
  // first colour byte from being swallowed by the chat panel.
  char line[512];
  // Longest case: 3 + 26 + 1 + 127 + 1 + 3 + 1 + 15 + 1 + 3 + 63 + 3 + 255
  // = 502 bytes, so the line always fits and is never cut.
  if (hasLocation && safeLocation[0] != '\0') {
    Format(line, sizeof(line), " \x01%s\x03%s\x01%s%s%s\x01 @ %s : %s",
           prefix, safeName, RANK_SEPARATOR, rankColor, safeRank, safeLocation, safeText);
  } else {
    Format(line, sizeof(line), " \x01%s\x03%s\x01%s%s%s\x01 : %s",
           prefix, safeName, RANK_SEPARATOR, rankColor, safeRank, safeText);
  }

  // A user message cannot be sent from inside a user message hook; the copy
  // goes out on the next frame to the same recipients.
  DataPack pack = new DataPack();
  pack.WriteCell(GetClientUserId(author));
  pack.WriteCell(allChat ? 1 : 0);
  pack.WriteString(line);
  pack.WriteCell(playersNum);
  for (int i = 0; i < playersNum; i++) {
    pack.WriteCell(players[i]);
  }
  RequestFrame(Frame_ResendChatLine, pack);
  return Plugin_Handled;
}

// Sends a chat line again with the right name in it.
public void Frame_ResendChatLine(DataPack pack) {
  pack.Reset();
  int author = GetClientOfUserId(pack.ReadCell());
  bool allChat = pack.ReadCell() != 0;
  char line[512];
  pack.ReadString(line, sizeof(line));
  int total = pack.ReadCell();
  int[] recipients = new int[total > 0 ? total : 1];
  int count = 0;
  for (int i = 0; i < total; i++) {
    int client = pack.ReadCell();
    if (IsValidClient(client) && !IsFakeClient(client)) {
      recipients[count++] = client;
    }
  }
  delete pack;

  if (author <= 0 || !IsValidClient(author) || count == 0) {
    return;
  }
  Handle msg = StartMessage("SayText2", recipients, count, USERMSG_RELIABLE | USERMSG_BLOCKHOOKS);
  if (msg == null) {
    return;
  }
  Protobuf pb = UserMessageToProtobuf(msg);
  pb.SetInt("ent_idx", author);
  pb.SetBool("chat", true);
  pb.SetString("msg_name", line);
  pb.AddString("params", "");
  pb.AddString("params", "");
  pb.AddString("params", "");
  pb.AddString("params", "");
  pb.SetBool("textallchat", allChat);
  EndMessage();
}
