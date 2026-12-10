const std = @import("std");
const win32 = @import("win32.zig");
const memory_reader = @import("memory_reader.zig");

const UI_MODULE_OFFSET: usize = 0x2B68;
const INDEX_START_OFFSET: usize = 0x1B08;
const INDEX_END_OFFSET: usize = 0x1B10;
const TEXT_START_OFFSET: usize = 0x1B20;

pub const ChatTypes = enum(u16) {
    Say = 0x0A,
    Shout = 0x0B,
    TellIncoming = 0x0D,
    Party = 0x0E,
    CrossParty = 0x20,
    Alliance = 0x0F,
    Yell = 0x1E,
    FreeCompany = 0x18,
    NoviceNetwork = 0x1B,
    CustomEmote = 0x1C,
    StandardEmote = 0x1D,
    Notice = 0x03,
    Echo = 0x38,
    SystemMessage = 0x39,
    SystemError = 0x3A,
    NPCDialogue = 0x3D,
    NPCDialogueAnnouncements = 0x44,
    Linkshell1 = 0x10,
    Linkshell2 = 0x11,
    Linkshell3 = 0x12,
    Linkshell4 = 0x13,
    Linkshell5 = 0x14,
    Linkshell6 = 0x15,
    Linkshell7 = 0x16,
    Linkshell8 = 0x17,
    CWLS1 = 0x25,
    CWLS2 = 0x65,
    CWLS3 = 0x66,
    CWLS4 = 0x67,
    CWLS5 = 0x68,
    CWLS6 = 0x69,
    CWLS7 = 0x6A,
    CWLS8 = 0x6B,
};

pub const ChatMessage = struct {
    chat_type: u16,
    sender: []const u8,
    text: []const u8,
};

fn parse_message(raw: []const u8) ?ChatMessage {
    // 記憶體中的 ChatMessage 結構： Header -> 0x1F -> Sender -> 0x1F -> Text
    // 至少要有 8 個 bytes 的標頭才是有效的聊天室訊息（時間 4 + ChatType 2 + 保留的 2 byte），再加上兩個用來分隔說話人的 0x1F 分隔符號 = 10 bytes
    // 所以只要 raw bytes 少於 10 bytes 就是無效訊息
    if (raw.len < 10) return null;

    const chat_type = std.mem.readInt(u16, raw[4..6], .little) & 0x7F;
    const after_header = raw[8..];
    const sender_start_i = std.mem.indexOfScalar(u8, after_header, 0x1F) orelse return null;
    const dialogue = after_header[sender_start_i + 1 ..]; // 因為找到的 index 是 0x1F，下一個字才開始是 dialogue，所以 +1
    const text_start_i = std.mem.indexOfScalar(u8, dialogue, 0x1F) orelse return null;

    return .{ .chat_type = chat_type, .sender = dialogue[0..text_start_i], .text = dialogue[text_start_i + 1 ..] };
}

pub const ChatReader = struct {
    handle: win32.HANDLE,
    fw_static: usize,
    prev_count: usize = 0,
    prev_end: usize = 0,
    initialized: bool = false,
    message_buf: [4096]u8 = undefined,

    pub fn next_message(self: *ChatReader) !?ChatMessage {
        const framework = try memory_reader.read_int(usize, self.handle, self.fw_static);
        const ui_module = try memory_reader.read_int(usize, self.handle, framework + UI_MODULE_OFFSET);

        const index_start = try memory_reader.read_int(usize, self.handle, ui_module + INDEX_START_OFFSET);
        const index_end = try memory_reader.read_int(usize, self.handle, ui_module + INDEX_END_OFFSET);
        const message_start = try memory_reader.read_int(usize, self.handle, ui_module + TEXT_START_OFFSET);
        if (index_end < index_start) return null;
        const count = (index_end - index_start) / 4;

        // 當第一次呼叫時對齊到最新位置
        if (!self.initialized or count < self.prev_count) {
            self.prev_count = count;
            self.prev_end = if (count > 0) try memory_reader.read_int(u32, self.handle, index_start + (count - 1) * 4) else 0;
            self.initialized = true;
            return null;
        }

        while (self.prev_count < count) {
            const current_end: usize = try memory_reader.read_int(u32, self.handle, index_start + self.prev_count * 4);
            const start_offset = self.prev_end;

            self.prev_count += 1;
            self.prev_end = current_end;

            if (current_end <= start_offset) continue;
            const len = @min(current_end - start_offset, self.message_buf.len);
            const raw = try memory_reader.read_bytes(self.handle, message_start + start_offset, self.message_buf[0..len]);
            if (parse_message(raw)) |msg| return msg;
        }
        return null;
    }
};
