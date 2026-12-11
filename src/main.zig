const std = @import("std");
const win32 = @import("win32.zig");
const memory_reader = @import("memory_reader.zig");
const chat = @import("chat_reader.zig");
const config = @import("config.zig");
const Io = std.Io;

const FFXIV_NAME: []const u8 = "ffxiv_dx11.exe";

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout_writer = &stdout_file_writer.interface;
    _ = win32.SetConsoleOutputCP(65001);
    var waiting: bool = false;
    const arena = init.arena.allocator();
    const cfg = try config.load(io, arena, "sigs_and_offsets.json");

    const pid = while (true) {
        if (memory_reader.find_pid(FFXIV_NAME)) |p| {
            try stdout_writer.print("成功找到FFXIV PID: {}\n", .{p});
            try stdout_writer.flush();
            waiting = false;
            break p;
        } else |_| {
            if (!waiting) {
                try stdout_writer.print("等待遊戲開啟中...\n", .{});
                try stdout_writer.flush();
                waiting = true;
            }
            try io.sleep(.fromSeconds(1), .awake);
        }
    };

    const module = try memory_reader.find_module(pid, FFXIV_NAME);
    const handle = try memory_reader.open_process(pid);
    defer _ = win32.CloseHandle(handle);

    try stdout_writer.print("已連上PID: {}, Base: 0x{x}\n", .{ pid, module.base });
    try stdout_writer.flush();

    const static_addr = module.base + 0x290F198;
    const name_offsets = [_]usize{ 0x118, 0xF8, 0x20, 0x38A8, 0x238, 0xF2 };
    const text_offsets = [_]usize{ 0x118, 0xF8, 0x20, 0x38A8, 0x350, 0x0 };
    var name_buf: [256]u8 = undefined;
    var text_buf: [1024]u8 = undefined;
    var old_text_buf: [1024]u8 = undefined;
    var old_text_len: usize = 0;

    const fw_match = try memory_reader.scan_pattern(handle, module.base, module.size, cfg.framework.pattern);
    const fw_static = try memory_reader.resolve_rip(handle, fw_match, cfg.framework.opcode_len);

    const atk_match = try memory_reader.scan_pattern(handle, module.base, module.size, cfg.atk_stage.pattern);
    const atk_static = try memory_reader.resolve_rip(handle, atk_match, cfg.atk_stage.opcode_len);

    try stdout_writer.print("Framework 偏移: 0x{X}\n", .{fw_static - module.base});
    try stdout_writer.print("AtkStage  偏移: 0x{X}\n", .{atk_static - module.base});
    try stdout_writer.flush();

    var chat_reader: chat.ChatReader = .{
        .handle = handle,
        .fw_static = fw_static,
        .offsets = cfg.chat,
    };

    while (true) {
        try io.sleep(.fromSeconds(1), .awake);

        while (chat_reader.next_message() catch null) |msg| {
            if (msg.chat_type == @backingInt(chat.ChatTypes.Say)) {
                try stdout_writer.print("[Say][{s}]: {s}\n", .{ msg.sender, msg.text });
                try stdout_writer.flush();
            }
            if (msg.chat_type == @backingInt(chat.ChatTypes.Echo)) {
                try stdout_writer.print("[Echo]: {s}\n", .{msg.text});
                try stdout_writer.flush();
            }
        }

        const text_addr = memory_reader.reslove_offsets(handle, static_addr, &text_offsets) catch continue;
        const text = memory_reader.read_string(handle, text_addr, &text_buf) catch "";

        if (text.len == 0) continue;
        if (std.mem.eql(u8, text, old_text_buf[0..old_text_len])) continue;

        @memcpy(old_text_buf[0..text.len], text);
        old_text_len = text.len;
        const name_addr = memory_reader.reslove_offsets(handle, static_addr, &name_offsets) catch continue;
        const name = memory_reader.read_string(handle, name_addr, &name_buf) catch "";
        try stdout_writer.print("[{s}]: {s}\n", .{ name, text });
        try stdout_writer.flush();
    }
}
