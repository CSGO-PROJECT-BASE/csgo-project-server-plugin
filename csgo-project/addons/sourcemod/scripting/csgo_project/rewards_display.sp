/**
 * =============================================================================
 * CS:GO Project — rewards_display.sp
 *
 * How a drop is shown to players: wear and rarity names, rarity colours, prices,
 * and the message to the whole server for a rare drop.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Drop presentation: wear bands, rarity colours, prices
// ---------------------------------------------------------------------------

/**
 * Valve's exterior band for a rolled float, matching the "(...)" suffix the
 * price sheet's market_hash_names are keyed by.
 */
void WearNameFromFloat(float wear, char[] buffer, int maxlen) {
  if (wear < 0.07) {
    strcopy(buffer, maxlen, "Factory New");
  } else if (wear < 0.15) {
    strcopy(buffer, maxlen, "Minimal Wear");
  } else if (wear < 0.38) {
    strcopy(buffer, maxlen, "Field-Tested");
  } else if (wear < 0.45) {
    strcopy(buffer, maxlen, "Well-Worn");
  } else {
    strcopy(buffer, maxlen, "Battle-Scarred");
  }
}

/**
 * Human-readable rarity tier name (launcher RarityTier order).
 */
void RarityNameFromTier(int rarity, char[] buffer, int maxlen) {
  static const char names[SKIN_RARITY_COUNT][] = {
    "Consumer Grade", "Industrial Grade", "Mil-Spec", "Restricted", "Classified", "Covert"
  };
  if (rarity < 0 || rarity >= SKIN_RARITY_COUNT) {
    rarity = 0;
  }
  strcopy(buffer, maxlen, names[rarity]);
}

/**
 * Chat colour escape for a rarity tier.
 *
 * This build does NOT render \x07RRGGBB true colour in chat: the client eats
 * the \x07 byte and prints the six hex digits as literal text ("B0C3D9eSports
 * 2014 Summer Case"). Only the single-byte palette 0x01-0x10 works, so the
 * mapping is a table of bytes, tunable live via csgop_rewards_rarity_colors —
 * run csgop_colortest to see what each byte actually looks like.
 *
 * Containers (cases, capsules, souvenir packages) are rolled with rarity 0,
 * which is also their real "Base Grade" colour, so they need no special case.
 */
void RarityColorCode(int rarity, char[] buffer, int maxlen) {
  if (rarity < 0 || rarity >= SKIN_RARITY_COUNT) {
    rarity = 0;
  }
  if (maxlen < 2) {
    if (maxlen > 0) {
      buffer[0] = '\0';
    }
    return;
  }
  buffer[0] = RarityColorByte(rarity);
  buffer[1] = '\0';
}

/**
 * Parses csgop_rewards_rarity_colors ("08 0B 0C 0E 07 02") into the palette
 * byte for one tier. A missing or unusable entry falls back to that tier's
 * built-in default, so one typo tints a single rarity instead of stripping
 * the colour off every drop line.
 *
 * Rejected: anything outside 0x01-0x10, and 0x0A / 0x0D specifically — those
 * are newline and carriage return, which would split the chat message.
 */
int RarityColorByte(int rarity) {
  static const int defaults[SKIN_RARITY_COUNT] = {0x08, 0x0B, 0x0C, 0x0E, 0x07, 0x02};
  if (rarity < 0 || rarity >= SKIN_RARITY_COUNT) {
    return 0x01;
  }
  char spec[64];
  g_RewardsRarityColorsCvar.GetString(spec, sizeof(spec));
  char parts[SKIN_RARITY_COUNT][8];
  int found = ExplodeString(spec, " ", parts, sizeof(parts), sizeof(parts[]));
  if (rarity >= found) {
    return defaults[rarity];
  }
  TrimString(parts[rarity]);
  int offset = (StrContains(parts[rarity], "0x", false) == 0) ? 2 : 0;
  int value = StringToInt(parts[rarity][offset], 16);
  if (value < 0x01 || value > 0x10 || value == 0x0A || value == 0x0D) {
    return defaults[rarity];
  }
  return value;
}

/**
 * Formats "$1,159.00" from the price the host sent. Returns false when the item has
 * no usable price, in which case the caller prints the name unpriced rather
 * than claiming a value of zero.
 */
static bool FormatItemPrice(int cents, char[] buffer, int maxlen) {
  if (cents <= 0) {
    buffer[0] = '\0';
    return false;
  }
  char digits[16];
  IntToString(cents / 100, digits, sizeof(digits));
  int len = strlen(digits);
  char grouped[24];
  int out = 0;
  for (int i = 0; i < len && out < sizeof(grouped) - 2; i++) {
    if (i > 0 && (len - i) % 3 == 0) {
      grouped[out++] = ',';
    }
    grouped[out++] = digits[i];
  }
  grouped[out] = '\0';
  Format(buffer, maxlen, "$%s.%02d", grouped, cents % 100);
  return true;
}

/**
 * Strips the chat-colour tokens Colorize() understands out of a player name,
 * so a persona like "{GREEN}admin" cannot recolour the announcement.
 */
void SanitizePersona(char[] persona, int maxlen) {
  ReplaceString(persona, maxlen, "{", "(");
  ReplaceString(persona, maxlen, "}", ")");
}

/**
 * Server-wide announcement for a high-tier drop, e.g.
 *   [CS:GO Project] A player just got dropped an AWP | Dragon Lore (Field-Tested)
 *   worth $6,060.00!
 * Gated on csgop_rewards_announce_rarity (default 4 = Classified/pink+).
 */
void AnnounceRareDrop(const char[] persona, const char[] itemName, int rarity,
                             float floatValue, const char[] price, bool priced) {
  char color[16], wear[24], rarityName[24];
  RarityColorCode(rarity, color, sizeof(color));
  WearNameFromFloat(floatValue, wear, sizeof(wear));
  RarityNameFromTier(rarity, rarityName, sizeof(rarityName));
  if (priced) {
    Csgop_MessageToAll("{GREEN}%s{NORMAL} just got dropped a %s%s{NORMAL} (%s) worth {GREEN}%s{NORMAL}!",
                      persona, color, itemName, wear, price);
  } else {
    Csgop_MessageToAll("{GREEN}%s{NORMAL} just got dropped a %s%s{NORMAL} (%s) — %s%s{NORMAL}!",
                      persona, color, itemName, wear, color, rarityName);
  }
}

/** One item a player got: its line in their chat, and the message to everybody for a rare one. */
void ShowDrop(int client, const char[] persona, const char[] itemName, int itemType, int rarity, float floatValue,
              int cents) {
  char color[16], wear[24], price[32];
  RarityColorCode(rarity, color, sizeof(color));
  bool priced = FormatItemPrice(cents, price, sizeof(price));
  if (client != -1) {
    if (itemType == INV_TYPE_SKIN) {
      WearNameFromFloat(floatValue, wear, sizeof(wear));
      if (priced) {
        PrintToChat(client, " \x04+\x01 %s%s\x01 (%s) — \x06%s", color, itemName, wear, price);
      } else {
        PrintToChat(client, " \x04+\x01 %s%s\x01 (%s)", color, itemName, wear);
      }
    } else if (priced) {
      PrintToChat(client, " \x04+\x01 %s%s\x01 — \x06%s", color, itemName, price);
    } else {
      PrintToChat(client, " \x04+\x01 %s%s", color, itemName);
    }
  }
  int announceMin = g_RewardsAnnounceRarityCvar.IntValue;
  if (itemType == INV_TYPE_SKIN && announceMin < SKIN_RARITY_COUNT && rarity >= announceMin) {
    AnnounceRareDrop(persona, itemName, rarity, floatValue, price, priced);
  }
}
