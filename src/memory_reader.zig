const std = @import("std");
const win32 = @import("win32.zig");

const errors = error{
    ProcessNotFound,
    SnapshotFailed,
    ModuleNotFound,
    OpenProcessFailed,
    NullPointer,
    ReadFailed,
    PatternNotFound,
};

// 因為從 win32 讀出來的 Process Name 是 u16 的寬字符，所以把它轉成 ascii 的 u8 來比
fn process_name_eql(wide: []const u16, ascii: []const u8) bool {
    for (ascii, 0..) |c, i| {
        if (i >= wide.len or wide[i] == 0) return false; // 確認長度正確
        if (wide[i] > 127) return false; // 確認是正常的 ASCII 符號
        // wide 從 u16 轉成 u8
        const w_char: u8 = @intCast(wide[i]);
        // 統一轉成小寫
        const w_letter: u8 = if (w_char >= 'A' and w_char <= 'Z') w_char + 32 else w_char;
        const a_letter: u8 = if (c >= 'A' and c <= 'Z') c + 32 else c;
        if (w_letter != a_letter) return false;
    }
    return ascii.len < wide.len and wide[ascii.len] == 0;
}

pub fn find_pid(target_name: []const u8) !win32.DWORD {
    const snap = win32.CreateToolhelp32Snapshot(win32.TH32CS_SNAPPROCESS, 0);
    if (snap == win32.INVALID_HANDLE_VALUE) return errors.SnapshotFailed;
    defer _ = win32.CloseHandle(snap);

    var process_entry: win32.PROCESSENTRY32W = undefined;
    process_entry.dwSize = @sizeOf(win32.PROCESSENTRY32W);

    if (win32.Process32FirstW(snap, &process_entry) == 0) return errors.ProcessNotFound;
    while (true) {
        if (process_name_eql(&process_entry.szExeFile, target_name)) return process_entry.th32ProcessID;
        if (win32.Process32NextW(snap, &process_entry) == 0) return errors.ProcessNotFound;
    }
}

pub const MoudleInfo = struct { base: usize, size: usize };

pub fn find_module(pid: win32.DWORD, target_name: []const u8) !MoudleInfo {
    const snap = win32.CreateToolhelp32Snapshot(win32.TH32CS_SNAPMODULE, pid);
    if (snap == win32.INVALID_HANDLE_VALUE) return errors.SnapshotFailed;
    defer _ = win32.CloseHandle(snap);

    var module_entry: win32.MODULEENTRY32W = undefined;
    module_entry.dwSize = @sizeOf(win32.MODULEENTRY32W);

    if (win32.Module32FirstW(snap, &module_entry) == 0) return errors.ModuleNotFound;
    while (true) {
        if (process_name_eql(&module_entry.szModule, target_name)) {
            return .{ .base = @intFromPtr(module_entry.modBaseAddr), .size = module_entry.modBaseSize };
        }
        if (win32.Module32NextW(snap, &module_entry) == 0) return errors.ModuleNotFound;
    }
}

pub fn open_process(pid: win32.DWORD) !win32.HANDLE {
    return win32.OpenProcess(win32.PROCESS_VM_READ | win32.PROCESS_QUERY_INFORMATION, 0, pid) orelse return errors.OpenProcessFailed;
}

pub fn read_int(comptime T: type, handle: win32.HANDLE, addr: usize) !T {
    const size = @sizeOf(T);
    var buf: [size]u8 = undefined;
    const data = try read_bytes(handle, addr, &buf);
    if (data.len != size) return errors.ReadFailed;
    return std.mem.readInt(T, &buf, .little);
}

pub fn reslove_offsets(handle: win32.HANDLE, static_addr: usize, offsets: []const usize) !usize {
    // 先對靜態的位址解一次指標，拿到本體
    var addr = try read_int(usize, handle, static_addr);
    if (offsets.len == 0) return addr;

    for (offsets[0 .. offsets.len - 1]) |offset| {
        addr = try read_int(usize, handle, addr + offset);
    }

    return addr + offsets[offsets.len - 1];
}

// 遇到 0 就結束讀取
pub fn read_string(handle: win32.HANDLE, addr: usize, buf: []u8) ![]const u8 {
    if (addr == 0) return errors.NullPointer;
    var bytes_read: usize = 0;

    const ok = win32.ReadProcessMemory(handle, @ptrFromInt(addr), buf.ptr, buf.len, &bytes_read);
    if (ok == 0 and bytes_read == 0) return errors.ReadFailed;
    const slice = buf[0..bytes_read];
    const end = std.mem.indexOfScalar(u8, slice, 0) orelse slice.len;

    return slice[0..end];
}

// 遇到 0 不會結束讀取
pub fn read_bytes(handle: win32.HANDLE, addr: usize, buf: []u8) ![]u8 {
    if (addr == 0) return errors.NullPointer;
    var bytes_read: usize = 0;

    const ok = win32.ReadProcessMemory(handle, @ptrFromInt(addr), buf.ptr, buf.len, &bytes_read);
    if (ok == 0 and bytes_read == 0) return errors.ReadFailed;
    return buf[0..bytes_read];
}

// 以 64KB 為一次搜尋相同的 pattern
pub fn scan_pattern(handle: win32.HANDLE, base: usize, module_size: usize, pattern: []const ?u8) !usize {
    const chunk_size: usize = 1024 * 64; // 64KB
    if (pattern.len == 0 or pattern.len >= chunk_size or module_size < pattern.len) return errors.PatternNotFound;

    var buf: [chunk_size]u8 = undefined;
    const step = chunk_size - (pattern.len - 1);
    var offset: usize = 0;

    while (offset < module_size) : (offset += step) {
        const to_read = @min(chunk_size, module_size - offset);
        const data = read_bytes(handle, base + offset, buf[0..to_read]) catch continue;
        if (data.len < pattern.len) continue;

        const max_i = data.len - pattern.len;
        var i: usize = 0;
        while (i <= max_i) : (i += 1) {
            var matched = true;
            for (pattern, 0..) |pattern_byte, j| {
                if (pattern_byte) |expected| {
                    if (data[i + j] != expected) {
                        matched = false;
                        break;
                    }
                }
            }
            if (matched) return base + offset + i;
        }
        if (offset + to_read >= module_size) break;
    }
    return errors.PatternNotFound;
}

pub fn resolve_rip(handle: win32.HANDLE, match_addr: usize, opcode_len: usize) !usize {
    const rel_addr = match_addr + opcode_len;
    const rel32 = try read_int(i32, handle, rel_addr);
    const rip_next: isize = @intCast(rel_addr + 4);
    return @intCast(rip_next + rel32);
}
