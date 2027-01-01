#!/usr/bin/env python3
# =============================================================================
# CS:GO Project - Case Watch anonymous recordings (8 Dec 2026)
#
# Makes a copy of a match recording (.dem) in which nobody can be recognised,
# for Case Watch reviewers. It runs on the game server box, inside the
# cs-demo-share service (demo-share.py), so the real names never leave the
# servers: the reviewer's game only ever gets the anonymous copy.
#
# What changes in the copy:
#   - Every player's name. The reported player is "The Suspect"; everyone
#     else is "Player 1", "Player 2" ... (bots are "Bot 1" ...), numbered in
#     the order they first appear. A player keeps the same name for the whole
#     match, even after a reconnect.
#   - Every Steam id: the player list's Steam id, Steam text id (STEAM_1:...)
#     and friends id, the Steam ids in game events and in voice packets. The
#     copy uses made-up ids in Steam's test universe, which Steam has no
#     profile or avatar for, so no profile picture can show. The Suspect is
#     always account 100 (the game locks the reviewer's view to it with
#     spec_lock_to_accountid 100); the others are 101, 102 ...
#   - Spray logos (the custom files in the player list) are taken out.
#   - Names inside chat, kill feed and server text (game events, chat, radio,
#     hint, vote and print messages) are swapped for the anonymous names.
#   - Messages that carry account ids, items or avatars are left out of the
#     copy: avatar pictures (net_PlayerAvatarData), the end of match player
#     data, rank reveals and updates, item drops, XP and quest updates, and
#     key-value and encrypted blobs. None of them are needed to watch a match.
#
# What stays: everything needed to watch the match - the game itself, voice
# (the voice packets keep their sound, only their Steam id changes) and chat
# text (players' own words are kept, so callouts can be heard and read).
#
# Chat and voice from the Suspect's team only (11 Dec 2026): the reviewer
# hears and reads what the Suspect could hear and read, so callouts that
# explain a play stay in, and the other team's talk is left out of the copy.
# Each player's team is read from the entity data (m_iTeamNum on the player),
# so it follows the half time side swap. Left out for players on the other
# team (or watching): voice packets, chat (SayText and SayText2) and radio
# text. Messages from the server itself (no player) are kept.
#
# Clan tags live in the entity data (the player resource), which this does not
# rewrite; the game blanks them itself while a Case Watch case plays
# (GC/client_progress.cpp).
#
# The recording file, briefly:
#   1072-byte header ("HL2DEMO"), then frames: command byte, int32 tick, byte
#   player slot. Packet frames (1 sign-on, 2 packet) carry 152 bytes of view
#   info, two int32 sequence numbers, an int32 length and the packet: a run
#   of messages, each a varint type, a varint length and a protobuf body.
#   Frame 9 (string tables) holds a bit-packed copy of every string table.
#   The player list is the "userinfo" string table: each entry's user data is
#   a 340-byte player_info_t. Those entries are bit-packed, so they are
#   rewritten in place, bit for bit, with fields of exactly the same size.
#
#   python3 cs_watch_anon.py <in.dem> <out.dem[.gz]> <suspect steam id 64>
# =============================================================================
import gzip
import math
import os
import re
import struct
import sys

SUSPECT_NAME = "The Suspect"
SUSPECT_ACCOUNT = 100
# CSteamID: universe 4 (Dev), account type 1 (individual), instance 1.
FAKE_ID_BASE = (4 << 56) | (1 << 52) | (1 << 32)
STEAM_ID_BASE = 76561197960265728
ANON_STEAM_TEXT = b"STEAM_ID_HIDDEN"

PLAYER_INFO_SIZE = 340
HEADER_SIZE = 1072

# Message types (netmessages.proto).
NET_SET_CONVAR = 6
SVC_SERVER_INFO = 8
SVC_CREATE_STRING_TABLE = 12
SVC_UPDATE_STRING_TABLE = 13
SVC_VOICE_DATA = 15
SVC_PRINT = 16
SVC_USER_MESSAGE = 23
SVC_GAME_EVENT = 25
SVC_PACKET_ENTITIES = 26
SVC_GAME_EVENT_LIST = 30
SVC_CMD_KEY_VALUES = 34
SVC_ENCRYPTED_DATA = 35
NET_PLAYER_AVATAR_DATA = 100
DROPPED_MESSAGES = {SVC_CMD_KEY_VALUES, SVC_ENCRYPTED_DATA, NET_PLAYER_AVATAR_DATA}

# User messages (cstrike15_usermessages.proto).
UM_SAY_TEXT = 5
UM_SAY_TEXT2 = 6
UM_TEXT_MSG = 7
UM_RADIO_TEXT = 22
UM_HINT_TEXT = 23
UM_KEY_HINT_TEXT = 24
UM_VOTE_START = 46
UM_VOTE_PASS = 47
UM_VOTE_FAILED = 48
UM_VOTE_SETUP = 49
# Player teams (m_iTeamNum): 2 terrorists, 3 counter-terrorists.
PLAYING_TEAMS = (2, 3)
MAX_PLAYERS = 64
TEXT_USER_MESSAGES = {UM_SAY_TEXT, UM_SAY_TEXT2, UM_TEXT_MSG, UM_RADIO_TEXT, UM_HINT_TEXT,
                      UM_KEY_HINT_TEXT, UM_VOTE_START, UM_VOTE_PASS, UM_VOTE_FAILED, UM_VOTE_SETUP}
# Account ids, items, ranks or avatars inside, and nothing a reviewer needs:
# VGUIMenu (the message of the day, titled with the server name, which on a
# player's own server is their name), AchievementEvent, ClientInfo, XRankGet, XRankUpd, ServerRankRevealAll,
# ServerRankUpdate, MarkAchievement, SendPlayerItemDrops, SendPlayerItemFound,
# XpUpdate, QuestProgress, ScoreLeaderboardData, PlayerDecalDigitalSignature,
# SurvivalStats, EndOfMatchAllPlayersData.
DROPPED_USER_MESSAGES = {1, 33, 39, 40, 41, 50, 52, 57, 61, 63, 65, 66, 67, 68, 73, 75}

# Game event key types (CSVCMsg_GameEventList).
KEY_STRING, KEY_FLOAT, KEY_LONG, KEY_SHORT, KEY_BYTE, KEY_BOOL, KEY_UINT64, KEY_WSTRING = 1, 2, 3, 4, 5, 6, 7, 8
NAME_KEYS = {"name", "oldname", "newname", "playername", "player_name", "username"}
ID_TEXT_KEYS = {"networkid", "steamid", "steam_id"}
WIPED_TEXT_KEYS = {"address", "ip"}
XUID_KEYS = {"xuid", "steamid64"}
ACCOUNT_KEYS = {"friendsid", "accountid", "account_id"}


class AnonError(Exception):
    pass


# --------------------------------------------------------------------------
# Protobuf wire format (just what is needed: read every field, write it back)
# --------------------------------------------------------------------------

def read_varint(data, index):
    result = 0
    shift = 0
    while True:
        if index >= len(data):
            raise AnonError("a number runs past the end of a message")
        byte = data[index]
        index += 1
        result |= (byte & 0x7F) << shift
        if not byte & 0x80:
            return result, index
        shift += 7
        if shift > 70:
            raise AnonError("a number in a message is too long")


def write_varint(value):
    if value < 0:
        value &= (1 << 64) - 1
    out = bytearray()
    while value >= 0x80:
        out.append((value & 0x7F) | 0x80)
        value >>= 7
    out.append(value)
    return bytes(out)


def pb_parse(data):
    """[(field, wire, value)]; value is an int for varints, bytes otherwise."""
    fields = []
    index = 0
    while index < len(data):
        tag, index = read_varint(data, index)
        field, wire = tag >> 3, tag & 7
        if wire == 0:
            value, index = read_varint(data, index)
        elif wire == 1:
            value = data[index:index + 8]
            index += 8
        elif wire == 5:
            value = data[index:index + 4]
            index += 4
        elif wire == 2:
            length, index = read_varint(data, index)
            value = data[index:index + length]
            index += length
        else:
            raise AnonError("unexpected field type %d in a message" % wire)
        if index > len(data):
            raise AnonError("a field runs past the end of a message")
        fields.append((field, wire, value))
    return fields


def pb_build(fields):
    out = bytearray()
    for field, wire, value in fields:
        out += write_varint((field << 3) | wire)
        if wire == 0:
            out += write_varint(value)
        elif wire in (1, 5):
            out += value
        else:
            out += write_varint(len(value))
            out += value
    return bytes(out)


def pb_first(fields, number, default=None):
    for field, _wire, value in fields:
        if field == number:
            return value
    return default


# --------------------------------------------------------------------------
# Source's bit buffers (least significant bit first)
# --------------------------------------------------------------------------

# Reads and writes single bits.
class BitBuffer:
    def __init__(self, data):
        self.data = bytearray(data)
        self.pos = 0
        self.size = len(self.data) * 8

    def bit(self):
        if self.pos >= self.size:
            raise AnonError("a string table runs past its end")
        value = (self.data[self.pos >> 3] >> (self.pos & 7)) & 1
        self.pos += 1
        return value

    def ubits(self, count):
        value = 0
        for shift in range(count):
            value |= self.bit() << shift
        return value

    def read_bytes(self, count):
        if self.pos & 7 == 0:
            start = self.pos >> 3
            if start + count > len(self.data):
                raise AnonError("a string table runs past its end")
            self.pos += count * 8
            return bytes(self.data[start:start + count])
        return bytes(self.ubits(8) for _ in range(count))

    def string(self, limit=4096):
        out = bytearray()
        while len(out) < limit:
            byte = self.ubits(8)
            if byte == 0:
                break
            out.append(byte)
        return bytes(out)

    def overwrite_bytes(self, bit_pos, new):
        """Puts `new` at bit position bit_pos, leaving every other bit as it was."""
        if bit_pos & 7 == 0:
            start = bit_pos >> 3
            self.data[start:start + len(new)] = new
            return
        for index, byte in enumerate(new):
            for shift in range(8):
                position = bit_pos + index * 8 + shift
                mask = 1 << (position & 7)
                if (byte >> shift) & 1:
                    self.data[position >> 3] |= mask
                else:
                    self.data[position >> 3] &= ~mask & 0xFF


# --------------------------------------------------------------------------
# Who is who
# --------------------------------------------------------------------------

def cstring(raw):
    return raw.split(b"\0", 1)[0]


def text(raw):
    return cstring(raw).decode("utf-8", "replace")


def fixed(raw_text, size):
    data = raw_text.encode("utf-8")[:size - 1]
    return data + b"\0" * (size - len(data))


class PlayerInfo:
    """player_info_t, as the userinfo string table carries it (big-endian)."""

    def __init__(self, data):
        if len(data) < PLAYER_INFO_SIZE:
            raise AnonError("a player entry is too short")
        self.raw = bytearray(data)
        self.xuid = struct.unpack(">Q", data[8:16])[0]
        self.name = text(data[16:144])
        self.user_id = struct.unpack(">I", data[144:148])[0]
        self.guid = text(data[148:181])
        self.friends_id = struct.unpack(">I", data[184:188])[0]
        self.friends_name = text(data[188:316])
        self.fake_player = data[316] != 0
        self.is_hltv = data[317] != 0

    def key(self):
        if self.is_hltv:
            return None
        if not self.fake_player and self.xuid > STEAM_ID_BASE:
            return "x%d" % self.xuid
        return "b" + self.name

    def anonymous(self, identity):
        out = bytearray(self.raw)
        out[8:16] = struct.pack(">Q", identity.fake_xuid if not self.fake_player else 0)
        out[16:144] = fixed(identity.name, 128)
        out[148:181] = fixed("BOT" if self.fake_player else ANON_STEAM_TEXT.decode(), 33)
        out[181:184] = b"\0\0\0"
        out[184:188] = struct.pack(">I", identity.account if not self.fake_player else 0)
        out[188:316] = b"\0" * 128
        out[320:340] = b"\0" * 20  # spray logo CRCs and files downloaded
        return bytes(out)


class Identity:
    def __init__(self, key, order):
        self.key = key
        self.order = order
        self.real_names = set()
        self.bot = key.startswith("b")
        self.name = ""
        self.account = 0
        self.fake_xuid = 0


# Keeps the new name of every player.
class People:
    def __init__(self, suspect):
        self.suspect = suspect
        self.by_key = {}
        self.by_user_id = {}
        self.real_names = set()
        self.real_xuids = set()
        self.suspect_seen = False

    def note(self, info):
        key = info.key()
        if key is None:
            return None
        identity = self.by_key.get(key)
        if identity is None:
            identity = Identity(key, len(self.by_key))
            self.by_key[key] = identity
        if info.user_id:
            self.by_user_id[info.user_id] = identity
        for name in (info.name, info.friends_name):
            if name:
                self.real_names.add(name)
        if info.xuid > STEAM_ID_BASE:
            self.real_xuids.add(info.xuid)
        return identity

    def note_name(self, name):
        if name:
            self.real_names.add(name)

    # Gets the list of names ready to swap.
    def finish(self):
        players = 0
        bots = 0
        for identity in sorted(self.by_key.values(), key=lambda i: i.order):
            if identity.key == "x%d" % self.suspect:
                identity.name = SUSPECT_NAME
                identity.account = SUSPECT_ACCOUNT
                self.suspect_seen = True
            elif identity.bot:
                bots += 1
                identity.name = "Bot %d" % bots
            else:
                players += 1
                identity.name = "Player %d" % players
                identity.account = SUSPECT_ACCOUNT + players
            identity.fake_xuid = FAKE_ID_BASE | identity.account if identity.account else 0
        # Longest first, so "Bob the Great" is swapped before "Bob".
        self.ordered_names = sorted(self.real_names, key=lambda n: (-len(n), n))


# --------------------------------------------------------------------------
# The recording
# --------------------------------------------------------------------------

def frames(data):
    """Yields (command, tick, slot, frame bytes before the payload, payload or None, extra)."""
    if len(data) < HEADER_SIZE or data[:8] != b"HL2DEMO\0":
        raise AnonError("this is not a match recording (.dem)")
    pos = HEADER_SIZE
    end = len(data)
    while pos < end:
        if pos + 6 > end:
            break  # a recording cut off at the end: the rest is dropped
        command = data[pos]
        tick, slot = struct.unpack("<iB", data[pos + 1:pos + 6])
        head = data[pos:pos + 6]
        pos += 6
        if command in (1, 2):
            if pos + 164 > end:
                break
            info = data[pos:pos + 160]
            length = struct.unpack("<i", data[pos + 160:pos + 164])[0]
            pos += 164
            if length < 0 or pos + length > end:
                break
            yield command, head, info, data[pos:pos + length]
            pos += length
        elif command == 3:
            yield command, head, b"", None
        elif command == 7:
            yield command, head, b"", None
            break
        elif command in (4, 6, 9):
            if pos + 4 > end:
                break
            length = struct.unpack("<i", data[pos:pos + 4])[0]
            pos += 4
            if length < 0 or pos + length > end:
                break
            yield command, head, b"", data[pos:pos + length]
            pos += length
        elif command in (5, 8):
            if pos + 8 > end:
                break
            extra = data[pos:pos + 4]
            length = struct.unpack("<i", data[pos + 4:pos + 8])[0]
            pos += 8
            if length < 0 or pos + length > end:
                break
            yield command, head, extra, data[pos:pos + length]
            pos += length
        else:
            raise AnonError("the recording has a frame type it should not have (%d)" % command)


def messages(packet):
    index = 0
    while index < len(packet):
        kind, index = read_varint(packet, index)
        length, index = read_varint(packet, index)
        if index + length > len(packet):
            raise AnonError("a message runs past the end of its packet")
        yield kind, packet[index:index + length]
        index += length


def build_messages(parts):
    out = bytearray()
    for kind, body in parts:
        out += write_varint(kind)
        out += write_varint(len(body))
        out += body
    return bytes(out)


class StringTables:
    """Which table id is the player list, per sign-on."""

    def __init__(self):
        self.reset()

    def reset(self):
        self.tables = []

    def created(self, name, max_entries, fixed_size, size_bits):
        self.tables.append((name, max_entries, fixed_size, size_bits))
        return len(self.tables) - 1

    def get(self, table_id):
        if 0 <= table_id < len(self.tables):
            return self.tables[table_id]
        return None


def walk_table_entries(data, count, max_entries, fixed_size, size_bits, on_user_data):
    """Reads a string table update; calls on_user_data(index, key, bit_pos, bytes, buffer).
    Returns the bit buffer (changed in place by on_user_data)."""
    buffer = BitBuffer(data)
    if buffer.bit():
        raise AnonError("a string table uses dictionary encoding, which recordings never do")
    entry_bits = max(0, max_entries.bit_length() - 1)
    last = -1
    history = []
    for _ in range(count):
        index = last + 1
        if not buffer.bit():
            index = buffer.ubits(entry_bits)
        last = index
        key = b""
        if buffer.bit():
            if buffer.bit():
                which = buffer.ubits(5)
                keep = buffer.ubits(5)
                if which >= len(history):
                    raise AnonError("a string table points at a string it does not have")
                key = history[which][:keep] + buffer.string()
            else:
                key = buffer.string()
        if buffer.bit():
            if fixed_size:
                buffer.ubits(size_bits)  # fixed-size data is never a player entry
            else:
                length = buffer.ubits(14)
                at = buffer.pos
                user_data = buffer.read_bytes(length)
                on_user_data(index, key, at, user_data, buffer)
        history.append(key[:32])
        if len(history) > 32:
            history.pop(0)
    return buffer


def walk_frame_tables(data, on_user_data):
    """Frame 9: every table, bit-packed. Calls on_user_data(table_name, index, key, bit_pos, bytes, buffer)."""
    buffer = BitBuffer(data)
    tables = buffer.ubits(8)
    for _ in range(tables):
        name = buffer.string(256).decode("utf-8", "replace")
        count = buffer.ubits(16)
        for index in range(count):
            key = buffer.string(4096)
            if buffer.bit():
                length = buffer.ubits(16)
                at = buffer.pos
                user_data = buffer.read_bytes(length)
                on_user_data(name, index, key, at, user_data, buffer)
        if buffer.bit():
            client = buffer.ubits(16)
            for _ in range(client):
                buffer.string(4096)
                if buffer.bit():
                    length = buffer.ubits(16)
                    buffer.read_bytes(length)
    return buffer



# --------------------------------------------------------------------------
# Entity data: send tables, baselines and packet entities
#
# Weapons carry their owner's account id (m_iAccountID, the original owner's
# Steam id in two halves) and their name tag (m_szCustomName); the player
# resource carries every clan tag; teams carry a clan id, name and logo. These
# sit inside bit-packed entity updates, so every update is read prop by prop
# (the same way the game does) to find them, and they are changed in place:
# ids keep their 32 bits, text keeps its length (filled with zero bytes, so
# the game shows nothing).
# --------------------------------------------------------------------------

F_UNSIGNED = 1 << 0
F_COORD = 1 << 1
F_NOSCALE = 1 << 2
F_NORMAL = 1 << 5
F_EXCLUDE = 1 << 6
F_INSIDEARRAY = 1 << 8
F_COLLAPSIBLE = 1 << 11
F_COORD_MP = 1 << 12
F_COORD_MP_LOWPRECISION = 1 << 13
F_COORD_MP_INTEGRAL = 1 << 14
F_CELL_COORD = 1 << 15
F_CELL_COORD_LOWPRECISION = 1 << 16
F_CELL_COORD_INTEGRAL = 1 << 17
F_CHANGES_OFTEN = 1 << 18
F_VARINT = 1 << 19

T_INT, T_FLOAT, T_VECTOR, T_VECTORXY, T_STRING, T_ARRAY, T_DATATABLE, T_INT64 = range(8)


class EntityError(AnonError):
    pass


# Reads bits.
class Reader:
    __slots__ = ("data", "pos", "size")

    def __init__(self, data):
        self.data = data
        self.pos = 0
        self.size = len(data) * 8

    def read(self, n):
        if n == 0:
            return 0
        pos = self.pos
        end = pos + n
        if end > self.size:
            raise EntityError("entity data runs past its end")
        i = pos >> 3
        value = int.from_bytes(self.data[i:(end + 7) >> 3], "little") >> (pos & 7)
        self.pos = end
        return value & ((1 << n) - 1)

    def bit(self):
        pos = self.pos
        if pos >= self.size:
            raise EntityError("entity data runs past its end")
        self.pos = pos + 1
        return (self.data[pos >> 3] >> (pos & 7)) & 1

    def varint(self, max_bytes):
        result = 0
        for count in range(max_bytes):
            byte = self.read(8)
            result |= (byte & 0x7F) << (7 * count)
            if not byte & 0x80:
                return result
        return result

    def ubitint(self):
        value = self.read(6)
        kind = value & 48
        if kind == 16:
            value = (value & 15) | (self.read(4) << 4)
        elif kind == 32:
            value = (value & 15) | (self.read(8) << 4)
        elif kind == 48:
            value = (value & 15) | (self.read(28) << 4)
        return value


class Prop:
    __slots__ = ("type", "name", "flags", "priority", "dt_name", "elements", "bits", "element", "full_name", "rule")

    def __init__(self, fields, pb_first):
        self.type = pb_first(fields, 1, 0)
        self.name = pb_first(fields, 2, b"").decode("utf-8", "replace")
        self.flags = pb_first(fields, 3, 0)
        self.priority = pb_first(fields, 4, 0)
        self.dt_name = pb_first(fields, 5, b"").decode("utf-8", "replace")
        self.elements = pb_first(fields, 6, 0)
        self.bits = pb_first(fields, 9, 0)
        self.element = None
        self.full_name = self.name
        self.rule = None


class Flat:
    __slots__ = ("prop", "element", "name", "rule")

    def __init__(self, prop, element, name):
        self.prop = prop
        self.element = element
        self.name = name
        self.rule = None


# Skips a number.
def read_float_skip(r, prop):
    f = prop.flags
    if f & F_COORD:
        intval = r.bit()
        fract = r.bit()
        if intval or fract:
            r.bit()
            if intval:
                r.read(14)
            if fract:
                r.read(5)
    elif f & (F_COORD_MP | F_COORD_MP_LOWPRECISION | F_COORD_MP_INTEGRAL):
        if f & F_COORD_MP:
            integral, low = False, False
        elif f & F_COORD_MP_LOWPRECISION:
            integral, low = False, True
        else:
            integral, low = True, False
        in_bounds = r.bit()
        if integral:
            if r.bit():
                r.bit()
                r.read(11 if in_bounds else 14)
        else:
            has_int = r.bit()
            r.bit()
            if has_int:
                r.read(11 if in_bounds else 14)
            r.read(3 if low else 5)
    elif f & F_NOSCALE:
        r.read(32)
    elif f & F_NORMAL:
        r.bit()
        r.read(11)
    elif f & F_CELL_COORD:
        r.read(prop.bits)
        r.read(5)
    elif f & F_CELL_COORD_LOWPRECISION:
        r.read(prop.bits)
        r.read(3)
    elif f & F_CELL_COORD_INTEGRAL:
        r.read(prop.bits)
    else:
        r.read(prop.bits)


def skip_prop(r, prop, element, edits):
    """Moves past one prop's value. When the prop has a rule, notes where its
    value is: edits.append((rule, pos, bits_or_len))."""
    t = prop.type
    if t == T_INT:
        if prop.rule == "team":
            # Read for the team list, not changed: ("team", value, 0).
            if prop.flags & F_VARINT:
                value = r.varint(5)
                if not prop.flags & F_UNSIGNED:
                    value = (value >> 1) ^ -(value & 1)
            else:
                value = r.read(prop.bits)
                if not prop.flags & F_UNSIGNED and prop.bits and value >> (prop.bits - 1) & 1:
                    value -= 1 << prop.bits
            edits.append(("team", value, 0))
        elif prop.flags & F_VARINT:
            r.varint(5)
        else:
            if prop.rule is not None:
                edits.append((prop.rule, r.pos, prop.bits))
            r.read(prop.bits)
    elif t == T_FLOAT:
        read_float_skip(r, prop)
    elif t == T_VECTOR:
        read_float_skip(r, prop)
        read_float_skip(r, prop)
        if prop.flags & F_NORMAL:
            r.bit()
        else:
            read_float_skip(r, prop)
    elif t == T_VECTORXY:
        read_float_skip(r, prop)
        read_float_skip(r, prop)
    elif t == T_STRING:
        length = r.read(9)
        if prop.rule is not None and length:
            edits.append((prop.rule, r.pos, length))
        r.pos += 8 * length
        if r.pos > r.size:
            raise EntityError("a string runs past the end of entity data")
    elif t == T_ARRAY:
        bits = 1
        n = prop.elements >> 1
        while n:
            bits += 1
            n >>= 1
        count = r.read(bits)
        for _ in range(count):
            skip_prop(r, element, None, edits)
    elif t == T_INT64:
        if prop.flags & F_VARINT:
            r.varint(10)
        elif prop.flags & F_UNSIGNED:
            r.read(32)
            r.read(prop.bits - 32)
        else:
            r.bit()
            r.read(32)
            r.read(prop.bits - 33)
    else:
        raise EntityError("unknown prop type %d" % t)


# The tables that say which values an entity has.
class SendTables:
    # Reads those tables.
    def __init__(self, payload, pb_parse, pb_first, read_varint, rule_for):
        self.tables = {}
        index = 0
        while True:
            _kind, index = read_varint(payload, index)
            length, index = read_varint(payload, index)
            body = payload[index:index + length]
            index += length
            fields = pb_parse(body)
            if pb_first(fields, 1, 0):
                break
            name = pb_first(fields, 2, b"").decode("utf-8", "replace")
            props = [Prop(pb_parse(v), pb_first) for f, w, v in fields if f == 4]
            self.tables[name] = props
        count = struct.unpack("<H", payload[index:index + 2])[0]
        index += 2
        self.classes = []
        for _ in range(count):
            class_id = struct.unpack("<H", payload[index:index + 2])[0]
            index += 2
            end = payload.index(b"\0", index)
            class_name = payload[index:end].decode("utf-8", "replace")
            index = end + 1
            end = payload.index(b"\0", index)
            dt_name = payload[index:end].decode("utf-8", "replace")
            index = end + 1
            self.classes.append((class_id, class_name, dt_name))
        self.class_bits = int(math.ceil(math.log2(len(self.classes)))) if self.classes else 0
        self.flat = {}
        self.rule_for = rule_for
        for class_id, class_name, dt_name in self.classes:
            self.flat[class_id] = self._flatten(dt_name)

    def _excludes(self, table_name, out):
        for prop in self.tables.get(table_name, []):
            if prop.flags & F_EXCLUDE:
                out.add((prop.dt_name, prop.name))
            if prop.type == T_DATATABLE:
                self._excludes(prop.dt_name, out)

    # Puts the tables of one entity in the order the game uses.
    def _flatten(self, dt_name):
        excludes = set()
        self._excludes(dt_name, excludes)
        flat = []
        self._gather(dt_name, "", excludes, flat)
        priorities = sorted(set([64] + [f.prop.priority for f in flat]))
        start = 0
        for priority in priorities:
            while True:
                cp = start
                while cp < len(flat):
                    prop = flat[cp].prop
                    if prop.priority == priority or (priority == 64 and prop.flags & F_CHANGES_OFTEN):
                        if start != cp:
                            flat[start], flat[cp] = flat[cp], flat[start]
                        start += 1
                        break
                    cp += 1
                if cp == len(flat):
                    break
        # Each flat entry's own prop copy carries the rule (the same Prop can
        # sit under different names in different classes).
        out = []
        for entry in flat:
            rule = self.rule_for(entry.name, entry.prop)
            if rule is not None:
                prop = Prop.__new__(Prop)
                for slot in Prop.__slots__:
                    setattr(prop, slot, getattr(entry.prop, slot))
                prop.rule = rule
                entry = Flat(prop, entry.element, entry.name)
            elif entry.prop.rule is not None:
                prop = Prop.__new__(Prop)
                for slot in Prop.__slots__:
                    setattr(prop, slot, getattr(entry.prop, slot))
                prop.rule = None
                entry = Flat(prop, entry.element, entry.name)
            out.append(entry)
        return out

    def _gather(self, table_name, prefix, excludes, flat):
        mine = []
        self._iterate(table_name, prefix, excludes, flat, mine)
        flat.extend(mine)

    def _iterate(self, table_name, prefix, excludes, flat, mine):
        props = self.tables.get(table_name)
        if props is None:
            raise EntityError("the recording's send tables are missing %s" % table_name)
        for i, prop in enumerate(props):
            if prop.flags & (F_INSIDEARRAY | F_EXCLUDE) or (table_name, prop.name) in excludes:
                continue
            if prop.type == T_DATATABLE:
                if prop.flags & F_COLLAPSIBLE:
                    self._iterate(prop.dt_name, prefix, excludes, flat, mine)
                else:
                    sub = prefix + (prop.name + "." if prop.name else "")
                    self._gather(prop.dt_name, sub, excludes, flat)
            elif prop.type == T_ARRAY:
                mine.append(Flat(prop, props[i - 1], prefix + prop.name))
            else:
                mine.append(Flat(prop, None, prefix + prop.name))


# Reads which values changed.
def read_field_indices(r):
    new_way = r.bit()
    indices = []
    last = -1
    while True:
        if new_way and r.bit():
            last += 1
            indices.append(last)
            continue
        if new_way and r.bit():
            value = r.read(3)
        else:
            value = r.read(7)
            kind = value & 96
            if kind == 32:
                value = (value & ~96) | (r.read(2) << 5)
            elif kind == 64:
                value = (value & ~96) | (r.read(4) << 5)
            elif kind == 96:
                value = (value & ~96) | (r.read(7) << 5)
        if value == 0xFFF:
            return indices
        last += 1 + value
        indices.append(last)


def read_update(r, flat, edits):
    for index in read_field_indices(r):
        if index >= len(flat):
            raise EntityError("an entity update names a field its class does not have")
        entry = flat[index]
        skip_prop(r, entry.prop, entry.element, edits)


def entity_rule(name, prop):
    """What to do with a prop, by its flattened name, or None."""
    parts = name.split(".")
    last = parts[-1]
    parents = parts[:-1]
    if prop.type == T_INT and last == "m_iTeamNum":
        return "team"  # only read, never changed: whose chat and voice the reviewer gets
    if prop.type == T_INT and not prop.flags & F_VARINT and prop.bits == 32:
        if last in ("m_OriginalOwnerXuidLow", "m_iAccountID", "m_unAccountID") or "m_nAccountIDs" in parents:
            return "account"
        if last == "m_OriginalOwnerXuidHigh":
            return "xuidhigh"
        if last == "m_iClanID":
            return "zero"
        if last == "m_iItemIDLow" or "m_arrTournamentActiveCasterAccounts" in parents:
            return "itemlow"  # this server's item ids carry the owner's account id here
        # Any other 32-bit number that turns out to be a player's account id
        # (item attributes such as autographs, for one) is swapped too.
        return "itemlow"
    if prop.type == T_STRING:
        if last in ("m_szCustomName", "m_szClanTeamname", "m_szTeamFlagImage", "m_szTeamLogoImage") \
                or "m_szClan" in parents:
            return "blank"
    return None


def overwrite_bits(data, pos, count, value):
    for shift in range(count):
        position = pos + shift
        mask = 1 << (position & 7)
        if (value >> shift) & 1:
            data[position >> 3] |= mask
        else:
            data[position >> 3] &= ~mask & 0xFF

# --------------------------------------------------------------------------
# The two passes
# --------------------------------------------------------------------------

# Takes every name and Steam id out of a recording, for Case Watch.
class Anonymiser:
    def __init__(self, data, suspect):
        self.data = data
        self.people = People(suspect)
        self.event_keys = {}  # event id -> (name, [(key name, type)])
        self.dropped = {}
        self.changed = {}
        self.send_tables = None
        self.entity_classes = {}  # entity index -> server class id
        self.account_map = {}     # real account id -> anonymous account id
        self.entity_teams = {}    # player entity index (slot + 1) -> m_iTeamNum
        self.baseline_teams = {}  # server class id -> m_iTeamNum in its baseline
        self.suspect_team = None  # the Suspect's team when last seen

    # -- pass 1: who is in the recording ------------------------------------

    # First time through: finds everybody who is in it.
    def collect(self):
        tables = StringTables()
        for command, _head, _info, payload in frames(self.data):
            if command in (1, 2):
                for kind, body in messages(payload):
                    if kind == SVC_SERVER_INFO:
                        tables.reset()
                    elif kind == SVC_CREATE_STRING_TABLE:
                        fields = pb_parse(body)
                        name = pb_first(fields, 1, b"").decode("utf-8", "replace")
                        max_entries = pb_first(fields, 2, 0)
                        fixed_size = pb_first(fields, 4, 0)
                        size_bits = pb_first(fields, 6, 0)
                        tables.created(name, max_entries, fixed_size, size_bits)
                        if name == "userinfo":
                            walk_table_entries(pb_first(fields, 8, b""), pb_first(fields, 3, 0), max_entries,
                                               fixed_size, size_bits, self._collect_entry)
                    elif kind == SVC_UPDATE_STRING_TABLE:
                        fields = pb_parse(body)
                        table = tables.get(pb_first(fields, 1, -1))
                        if table and table[0] == "userinfo":
                            walk_table_entries(pb_first(fields, 3, b""), pb_first(fields, 2, 0), table[1],
                                               table[2], table[3], self._collect_entry)
                    elif kind == SVC_GAME_EVENT_LIST:
                        self._read_event_list(body)
                    elif kind == SVC_GAME_EVENT:
                        self._collect_event(body)
            elif command == 6:
                self.send_tables = SendTables(payload, pb_parse, pb_first, read_varint, entity_rule)
            elif command == 9:
                walk_frame_tables(payload, self._collect_frame_entry)
        self.people.finish()
        for identity in self.people.by_key.values():
            if identity.key.startswith("x"):
                real = int(identity.key[1:]) - STEAM_ID_BASE
                self.account_map[real & 0xFFFFFFFF] = identity.account

    def _collect_entry(self, _index, _key, _at, user_data, _buffer):
        if len(user_data) >= PLAYER_INFO_SIZE:
            self.people.note(PlayerInfo(user_data))

    def _collect_frame_entry(self, table, index, key, at, user_data, buffer):
        if table == "userinfo":
            self._collect_entry(index, key, at, user_data, buffer)

    def _read_event_list(self, body):
        for field, _wire, value in pb_parse(body):
            if field != 1:
                continue
            descriptor = pb_parse(value)
            event_id = pb_first(descriptor, 1, -1)
            name = pb_first(descriptor, 2, b"").decode("utf-8", "replace")
            keys = []
            for kfield, _kw, kvalue in descriptor:
                if kfield == 3:
                    key = pb_parse(kvalue)
                    keys.append((pb_first(key, 2, b"").decode("utf-8", "replace"), pb_first(key, 1, 0)))
            self.event_keys[event_id] = (name, keys)

    def _event_values(self, body):
        fields = pb_parse(body)
        event_id = pb_first(fields, 2, -1)
        name, keys = self.event_keys.get(event_id, ("", []))
        values = [value for field, _wire, value in fields if field == 3]
        return fields, name, keys, values

    def _collect_event(self, body):
        _fields, _name, keys, values = self._event_values(body)
        for (key_name, _type), value in zip(keys, values):
            if key_name in NAME_KEYS:
                parsed = pb_parse(value)
                raw = pb_first(parsed, 2)
                if raw:
                    self.people.note_name(raw.decode("utf-8", "replace"))

    # -- pass 2: the anonymous copy -----------------------------------------

    def _header(self):
        """The file header: server name and recorder name, with names swapped
        (on a player's own server both can be the player's name)."""
        header = bytearray(self.data[:HEADER_SIZE])
        for start in (16, 276):
            old = text(bytes(header[start:start + 260]))
            new = self.swap_names(old)
            if new != old:
                header[start:start + 260] = fixed(new, 260)
                self._count(self.changed, "header")
        return bytes(header)

    # Second time through: writes the recording again without names.
    def write(self, out):
        out.write(self._header())
        tables = StringTables()
        self.slots = {}  # player slot -> identity (the userinfo entry index)
        for command, head, info, payload in frames(self.data):
            if command in (1, 2):
                packet = self._packet(payload, tables)
                out.write(head)
                out.write(info)
                out.write(struct.pack("<i", len(packet)))
                out.write(packet)
            elif command in (3, 7):
                out.write(head)
            elif command in (4, 6):
                out.write(head)
                out.write(struct.pack("<i", len(payload)))
                out.write(payload)
            elif command == 9:
                buffer = walk_frame_tables(payload, self._frame_entry)
                new = bytes(buffer.data)
                out.write(head)
                out.write(struct.pack("<i", len(new)))
                out.write(new)
            elif command in (5, 8):
                out.write(head)
                out.write(info)
                out.write(struct.pack("<i", len(payload)))
                out.write(payload)

    def _count(self, table, what):
        table[what] = table.get(what, 0) + 1

    # Changes one packet.
    def _packet(self, packet, tables):
        parts = []
        for kind, body in messages(packet):
            if kind in DROPPED_MESSAGES:
                self._count(self.dropped, "message %d" % kind)
                continue
            if kind == SVC_SERVER_INFO:
                tables.reset()
                body = self._server_info(body)
            elif kind == SVC_CREATE_STRING_TABLE:
                fields = pb_parse(body)
                name = pb_first(fields, 1, b"").decode("utf-8", "replace")
                max_entries = pb_first(fields, 2, 0)
                fixed_size = pb_first(fields, 4, 0)
                size_bits = pb_first(fields, 6, 0)
                tables.created(name, max_entries, fixed_size, size_bits)
                handler = self._table_handler(name)
                if handler is not None:
                    buffer = walk_table_entries(pb_first(fields, 8, b""), pb_first(fields, 3, 0), max_entries,
                                                fixed_size, size_bits, handler)
                    body = pb_build([(f, w, bytes(buffer.data) if f == 8 else v) for f, w, v in fields])
            elif kind == SVC_UPDATE_STRING_TABLE:
                fields = pb_parse(body)
                table = tables.get(pb_first(fields, 1, -1))
                handler = self._table_handler(table[0]) if table else None
                if handler is not None:
                    buffer = walk_table_entries(pb_first(fields, 3, b""), pb_first(fields, 2, 0), table[1],
                                                table[2], table[3], handler)
                    body = pb_build([(f, w, bytes(buffer.data) if f == 3 else v) for f, w, v in fields])
            elif kind == SVC_PACKET_ENTITIES:
                body = self._packet_entities(body)
            elif kind == SVC_VOICE_DATA:
                body = self._voice(body)
                if body is None:
                    continue
            elif kind == SVC_PRINT:
                body = self._print(body)
            elif kind == SVC_USER_MESSAGE:
                body = self._user_message(body)
                if body is None:
                    continue
            elif kind == SVC_GAME_EVENT:
                body = self._event(body)
            parts.append((kind, body))
        return build_messages(parts)

    def _table_handler(self, name):
        if name == "userinfo":
            return self._entry
        if name == "instancebaseline":
            return self._baseline
        return None

    def _apply_entity_edits(self, data, edits):
        """Changes the noted props in `data` (a bytearray) in place."""
        for rule, pos, size in edits:
            if rule == "team":
                continue
            if rule == "blank":
                for index in range(size):
                    overwrite_bits(data, pos + index * 8, 8, 0)
                self._count(self.changed, "entity text")
                continue
            reader = Reader(data)
            reader.pos = pos
            value = reader.read(32)
            if rule == "account":
                new = self.account_map.get(value, 0) if value else 0
            elif rule == "itemlow":
                new = self.account_map.get(value, value)
            elif rule == "xuidhigh":
                new = (FAKE_ID_BASE >> 32) if value == (STEAM_ID_BASE >> 32) else value
            else:
                new = 0
            if new != value:
                overwrite_bits(data, pos, 32, new)
                self._count(self.changed, "entity ids")

    # Changes the starting values of an entity.
    def _baseline(self, _index, key, at, user_data, buffer):
        if self.send_tables is None or not user_data:
            return
        try:
            class_id = int(key.decode("ascii"))
        except (ValueError, UnicodeDecodeError):
            return
        flat = self.send_tables.flat.get(class_id)
        if flat is None:
            return
        edits = []
        read_update(Reader(user_data), flat, edits)
        teams = [value for rule, value, _size in edits if rule == "team"]
        if teams:
            self.baseline_teams[class_id] = teams[-1]
        edits = [edit for edit in edits if edit[0] != "team"]
        if edits:
            data = bytearray(user_data)
            self._apply_entity_edits(data, edits)
            buffer.overwrite_bytes(at, bytes(data))

    # Changes the entities in one packet.
    def _packet_entities(self, body):
        if self.send_tables is None:
            raise AnonError("the recording has entity data before its send tables")
        fields = pb_parse(body)
        updates = pb_first(fields, 2, 0)
        data = pb_first(fields, 7, b"")
        reader = Reader(data)
        tables = self.send_tables
        classes = self.entity_classes
        current = -1
        edits = []
        teams = self.entity_teams
        for _ in range(updates):
            current += 1 + reader.ubitint()
            start = len(edits)
            if reader.bit():
                if reader.bit():
                    classes.pop(current, None)
                continue
            elif reader.bit():
                class_id = reader.read(tables.class_bits)
                reader.read(10)  # serial number
                flat = tables.flat.get(class_id)
                if flat is None:
                    raise AnonError("an entity has a class the send tables do not have")
                classes[current] = class_id
                if 1 <= current <= MAX_PLAYERS and class_id in self.baseline_teams:
                    teams[current] = self.baseline_teams[class_id]  # made from its baseline
                read_update(reader, flat, edits)
            else:
                class_id = classes.get(current)
                if class_id is None:
                    raise AnonError("an entity is updated before it was made")
                read_update(reader, tables.flat[class_id], edits)
            if 1 <= current <= MAX_PLAYERS:
                for rule, value, _size in edits[start:]:
                    if rule == "team":
                        teams[current] = value
        edits = [edit for edit in edits if edit[0] != "team"]
        if not edits:
            return body
        changed = bytearray(data)
        self._apply_entity_edits(changed, edits)
        return pb_build([(f, w, bytes(changed) if f == 7 else v) for f, w, v in fields])

    def _entry(self, index, _key, at, user_data, buffer):
        if len(user_data) < PLAYER_INFO_SIZE:
            return
        info = PlayerInfo(user_data)
        identity = self.people.by_key.get(info.key()) if info.key() else None
        if identity is None:
            self.slots.pop(index, None)
            return
        self.slots[index] = identity
        buffer.overwrite_bytes(at, info.anonymous(identity)[:PLAYER_INFO_SIZE])
        self._count(self.changed, "player entries")

    def _frame_entry(self, table, index, key, at, user_data, buffer):
        if table == "userinfo":
            self._entry(index, key, at, user_data, buffer)
        elif table == "instancebaseline":
            self._baseline(index, key, at, user_data, buffer)

    # -- whose chat and voice the reviewer gets --------------------------------

    def _team_of_suspect(self):
        for slot, identity in self.slots.items():
            if identity.account == SUSPECT_ACCOUNT and not identity.bot:
                team = self.entity_teams.get(slot + 1)
                if team in PLAYING_TEAMS:
                    self.suspect_team = team
                break
        return self.suspect_team

    def _hears(self, slot):
        """True for the Suspect and players on the Suspect's team right now."""
        identity = self.slots.get(slot)
        if identity is not None and identity.account == SUSPECT_ACCOUNT and not identity.bot:
            return True
        team = self._team_of_suspect()
        return team is not None and self.entity_teams.get(slot + 1) == team

    def _voice(self, body):
        fields = pb_parse(body)
        client = pb_first(fields, 1, -1)
        if pb_first(fields, 6, 0) or not self._hears(client):
            self._count(self.dropped, "voice from the other team")
            return None
        identity = self.slots.get(client)
        new_xuid = identity.fake_xuid if identity else 0
        out = []
        for field, wire, value in fields:
            if field == 3 and wire == 1:
                value = struct.pack("<Q", new_xuid)
            out.append((field, wire, value))
        return pb_build(out)

    def swap_names(self, value):
        """Every real name in a piece of text, swapped for its anonymous name."""
        if not value:
            return value
        for real in self.people.ordered_names:
            if len(real) < 2 or real not in value:
                continue
            replacement = self.anonymous_name(real)
            if len(real) < 4:
                value = re.sub(r"(?<!\w)" + re.escape(real) + r"(?!\w)", replacement, value)
            else:
                value = value.replace(real, replacement)
        for xuid in self.people.real_xuids:
            account = xuid - STEAM_ID_BASE
            for shown in (str(xuid), "STEAM_1:%d:%d" % (account & 1, account >> 1),
                          "STEAM_0:%d:%d" % (account & 1, account >> 1), "[U:1:%d]" % account):
                if shown in value:
                    value = value.replace(shown, ANON_STEAM_TEXT.decode())
        return value

    def anonymous_name(self, real):
        identity = self._identity_by_real_name(real)
        return identity.name if identity else "Player"

    def _identity_by_real_name(self, real):
        cache = getattr(self, "_name_cache", None)
        if cache is None:
            cache = {}
            self._name_cache = cache
        if real in cache:
            return cache[real]
        found = None
        for identity in self.people.by_key.values():
            if real in getattr(identity, "real_names", ()):
                found = identity
                break
        cache[real] = found
        return found

    def _server_info(self, body):
        # CSVCMsg_ServerInfo field 19 is the server name.
        out = []
        for field, wire, value in pb_parse(body):
            if field == 19 and wire == 2:
                new = self.swap_names(value.decode("utf-8", "replace")).encode("utf-8")
                if new != value:
                    self._count(self.changed, "server name")
                value = new
            out.append((field, wire, value))
        return pb_build(out)

    def _print(self, body):
        fields = pb_parse(body)
        out = []
        for field, wire, value in fields:
            if field == 1 and wire == 2:
                new = self.swap_names(value.decode("utf-8", "replace")).encode("utf-8")
                if new != value:
                    self._count(self.changed, "print messages")
                value = new
            out.append((field, wire, value))
        return pb_build(out)

    # Changes chat lines.
    def _user_message(self, body):
        fields = pb_parse(body)
        kind = pb_first(fields, 1, -1)
        if kind in DROPPED_USER_MESSAGES:
            self._count(self.dropped, "user message %d" % kind)
            return None
        if kind not in TEXT_USER_MESSAGES:
            return body
        inner = pb_parse(pb_first(fields, 2, b""))
        # SayText and SayText2 name the sender by entity index in field 1,
        # RadioText in field 2. 0 is the server itself: always kept.
        sender_field = {UM_SAY_TEXT: 1, UM_SAY_TEXT2: 1, UM_RADIO_TEXT: 2}.get(kind)
        if sender_field is not None:
            entity = pb_first(inner, sender_field, 0)
            if 1 <= entity <= MAX_PLAYERS and not self._hears(entity - 1):
                self._count(self.dropped, "chat from the other team")
                return None
        sender = None
        if kind == UM_SAY_TEXT2:
            sender = self.slots.get(pb_first(inner, 1, 0) - 1)
        new_inner = []
        param_index = 0
        for field, wire, value in inner:
            if wire == 2:
                as_text = value.decode("utf-8", "replace")
                if kind == UM_SAY_TEXT2 and field == 4:
                    if param_index == 0 and sender is not None:
                        as_text = sender.name
                    else:
                        as_text = self.swap_names(as_text)
                    param_index += 1
                else:
                    as_text = self.swap_names(as_text)
                new_value = as_text.encode("utf-8")
                if new_value != value:
                    self._count(self.changed, "user message %d" % kind)
                value = new_value
            new_inner.append((field, wire, value))
        built = pb_build(new_inner)
        return pb_build([(f, w, built if f == 2 else v) for f, w, v in fields])

    # Changes one event.
    def _event(self, body):
        fields, _name, keys, values = self._event_values(body)
        if not keys:
            return body
        user_id = None
        for (key_name, key_type), value in zip(keys, values):
            if key_name == "userid":
                user_id = pb_first(pb_parse(value), 5, pb_first(pb_parse(value), 4))
        identity = self.people.by_user_id.get(user_id) if user_id is not None else None
        new_values = []
        touched = False
        for (key_name, key_type), value in zip(keys, values):
            key = pb_parse(value)
            if key_type in (KEY_STRING, KEY_WSTRING):
                field = 2 if key_type == KEY_STRING else 9
                raw = pb_first(key, field)
                if raw is not None:
                    old = raw.decode("utf-8", "replace")
                    if key_name in NAME_KEYS:
                        new = identity.name if identity is not None else self.swap_names(old)
                    elif key_name in ID_TEXT_KEYS:
                        new = old if old in ("BOT", "") else ANON_STEAM_TEXT.decode()
                    elif key_name in WIPED_TEXT_KEYS:
                        new = ""
                    else:
                        new = self.swap_names(old)
                    if new != old:
                        touched = True
                        key = [(f, w, new.encode("utf-8") if f == field else v) for f, w, v in key]
            elif key_type == KEY_UINT64 and key_name in XUID_KEYS:
                key = [(f, w, (identity.fake_xuid if identity else 0) if f == 8 else v) for f, w, v in key]
                touched = True
            elif key_type == KEY_LONG and key_name in ACCOUNT_KEYS:
                key = [(f, w, (identity.account if identity else 0) if f == 4 else v) for f, w, v in key]
                touched = True
            new_values.append(pb_build(key))
        if not touched:
            return body
        self._count(self.changed, "game events")
        out = []
        index = 0
        for field, wire, value in fields:
            if field == 3:
                value = new_values[index] if index < len(new_values) else value
                index += 1
            out.append((field, wire, value))
        return pb_build(out)


def anonymise_bytes(data, suspect):
    worker = Anonymiser(data, suspect)
    worker.collect()
    # Each identity's real names (player list names and renames by user id).
    for identity in worker.people.by_key.values():
        identity.real_names = set()
    _fill_real_names(worker)
    import io
    out = io.BytesIO()
    worker.write(out)
    report = {
        "players": len(worker.people.by_key),
        "suspect_found": worker.people.suspect_seen,
        "changed": worker.changed,
        "dropped": worker.dropped,
    }
    return out.getvalue(), report


def _fill_real_names(worker):
    """Pass 1 again, lightly: which real names belong to which person."""
    tables = StringTables()
    people = worker.people

    def entry(_index, _key, _at, user_data, _buffer):
        if len(user_data) >= PLAYER_INFO_SIZE:
            info = PlayerInfo(user_data)
            identity = people.by_key.get(info.key()) if info.key() else None
            if identity is not None:
                for name in (info.name, info.friends_name):
                    if name:
                        identity.real_names.add(name)

    def frame_entry(table, index, key, at, user_data, buffer):
        if table == "userinfo":
            entry(index, key, at, user_data, buffer)

    for command, _head, _info, payload in frames(worker.data):
        if command in (1, 2):
            for kind, body in messages(payload):
                if kind == SVC_SERVER_INFO:
                    tables.reset()
                elif kind == SVC_CREATE_STRING_TABLE:
                    fields = pb_parse(body)
                    name = pb_first(fields, 1, b"").decode("utf-8", "replace")
                    max_entries = pb_first(fields, 2, 0)
                    tables.created(name, max_entries, pb_first(fields, 4, 0), pb_first(fields, 6, 0))
                    if name == "userinfo":
                        walk_table_entries(pb_first(fields, 8, b""), pb_first(fields, 3, 0), max_entries,
                                           pb_first(fields, 4, 0), pb_first(fields, 6, 0), entry)
                elif kind == SVC_UPDATE_STRING_TABLE:
                    fields = pb_parse(body)
                    table = tables.get(pb_first(fields, 1, -1))
                    if table and table[0] == "userinfo":
                        walk_table_entries(pb_first(fields, 3, b""), pb_first(fields, 2, 0), table[1], table[2],
                                           table[3], entry)
                elif kind == SVC_GAME_EVENT:
                    _fields, _name, keys, values = worker._event_values(body)
                    user_id = None
                    names = []
                    for (key_name, key_type), value in zip(keys, values):
                        parsed = pb_parse(value)
                        if key_name == "userid":
                            user_id = pb_first(parsed, 5, pb_first(parsed, 4))
                        elif key_name in NAME_KEYS and key_type == KEY_STRING:
                            raw = pb_first(parsed, 2)
                            if raw:
                                names.append(raw.decode("utf-8", "replace"))
                    identity = people.by_user_id.get(user_id) if user_id is not None else None
                    if identity is not None:
                        identity.real_names.update(names)
        elif command == 9:
            walk_frame_tables(payload, frame_entry)


def anonymise_file(source, target, suspect):
    """Reads `source`, writes the anonymous copy to `target` (gzipped when it
    ends in .gz), through a temporary file so a half copy is never left."""
    with open(source, "rb") as handle:
        data = handle.read()
    result, report = anonymise_bytes(data, int(suspect))
    temporary = target + ".part"
    if target.endswith(".gz"):
        with gzip.open(temporary, "wb", compresslevel=6) as handle:
            handle.write(result)
    else:
        with open(temporary, "wb") as handle:
            handle.write(result)
    os.replace(temporary, target)
    report["bytes"] = len(result)
    return report


def main(argv):
    if len(argv) != 4:
        sys.stderr.write("usage: cs_watch_anon.py <in.dem> <out.dem[.gz]> <suspect steam id 64>\n")
        return 2
    try:
        report = anonymise_file(argv[1], argv[2], argv[3])
    except (AnonError, OSError, ValueError) as error:
        sys.stderr.write("could not make the anonymous copy: %s\n" % error)
        return 1
    print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
