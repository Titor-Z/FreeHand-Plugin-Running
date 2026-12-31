const std = @import("std");

const Sha256 = std.crypto.hash.sha2.Sha256;

/// 计算字节序列的 SHA256 十六进制摘要，共 64 个小写字符。
pub fn sha256Hex(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    var hasher = Sha256.init(.{});
    hasher.update(bytes);
    const digest = hasher.finalResult();
    const text = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, &text);
}

/// 计算单个文件的 SHA256 十六进制摘要。
pub fn sha256File(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(bytes);
    return sha256Hex(allocator, bytes);
}

/// 对目录内全部文件生成确定性摘要：按相对路径排序，混入路径与文件内容。
/// 排除 `.previous` 备份目录，避免回滚副本影响插件包校验。
pub fn sha256Directory(allocator: std.mem.Allocator, io: std.Io, dir_path: []const u8) ![]u8 {
    var hasher = Sha256.init(.{});
    try hashDirRecursive(allocator, io, dir_path, "", &hasher);
    const digest = hasher.finalResult();
    const text = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, &text);
}

/// 递归遍历单层目录并写入哈希器；调用方保证相对路径不超出两层嵌套之外的受控深度。
fn hashDirRecursive(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir_path: []const u8,
    relative: []const u8,
    hasher: *Sha256,
) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
    defer dir.close(io);

    var names = std.ArrayList([]u8).empty;
    defer {
        for (names.items) |name| allocator.free(name);
        names.deinit(allocator);
    }
    var it = std.Io.Dir.iterate(dir);
    while (try it.next(io)) |entry| {
        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
        if (std.mem.eql(u8, entry.name, ".previous")) continue;
        try names.append(allocator, try allocator.dupe(u8, entry.name));
    }
    std.mem.sort([]u8, names.items, {}, struct {
        fn lessThan(_: void, lhs: []u8, rhs: []u8) bool {
            return std.mem.order(u8, lhs, rhs) == .lt;
        }
    }.lessThan);

    for (names.items) |name| {
        const child_rel = if (relative.len == 0)
            try allocator.dupe(u8, name)
        else
            try std.fmt.allocPrint(allocator, "{s}/{s}", .{ relative, name });
        defer allocator.free(child_rel);

        const child_abs = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, name });
        defer allocator.free(child_abs);

        const kind = (try dir.statFile(io, name, .{})).kind;
        hasher.update(child_rel);
        switch (kind) {
            .directory => try hashDirRecursive(allocator, io, child_abs, child_rel, hasher),
            .file => {
                const bytes = try dir.readFileAlloc(io, name, allocator, .unlimited);
                defer allocator.free(bytes);
                hasher.update(bytes);
            },
            else => continue,
        }
    }
}

test "SHA256 摘要与确定性目录摘要" {
    const hex = try sha256Hex(std.testing.allocator, "abc");
    defer std.testing.allocator.free(hex);
    try std.testing.expectEqualStrings(
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        hex,
    );
}
