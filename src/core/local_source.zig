const std = @import("std");
const Manifest = @import("manifest.zig").Manifest;
const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const hash = @import("hash.zig");

/// 本地目录包来源：首切安装通道，只做清单读取、目录摘要与文件复制。
pub const LocalSource = struct {
    allocator: std.mem.Allocator,
    io: std.Io,

    /// 读取并解析来源目录下的 manifest.json，限制 1 MiB。
    pub fn readManifest(self: *const LocalSource, source_dir: []const u8) !Manifest {
        const manifest_path = try std.fmt.allocPrint(self.allocator, "{s}/manifest.json", .{source_dir});
        defer self.allocator.free(manifest_path);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(self.io, manifest_path, self.allocator, .limited(1024 * 1024));
        defer self.allocator.free(bytes);
        return Manifest.parse(self.allocator, bytes);
    }

    /// 计算来源目录的确定性摘要，作为安装记录与更新校验依据。
    pub fn directoryHash(self: *const LocalSource, source_dir: []const u8) ![]u8 {
        return hash.sha256Directory(self.allocator, self.io, source_dir);
    }

    /// 将来源目录复制到目标目录，跳过 `.previous` 备份目录。
    pub fn copyInto(self: *const LocalSource, source_dir: []const u8, dest_dir: []const u8) !void {
        try std.Io.Dir.cwd().createDirPath(self.io, dest_dir);
        try copyTree(self.allocator, self.io, source_dir, dest_dir);
    }
};

/// 递归复制单层目录内容到目标目录；目录深度受插件包结构约束。
fn copyTree(allocator: std.mem.Allocator, io: std.Io, source_dir_path: []const u8, dest_dir_path: []const u8) !void {
    var source = try std.Io.Dir.cwd().openDir(io, source_dir_path, .{ .iterate = true });
    defer source.close(io);
    var dest = try std.Io.Dir.cwd().openDir(io, dest_dir_path, .{});
    defer dest.close(io);

    var it = std.Io.Dir.iterate(source);
    while (try it.next(io)) |entry| {
        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
        if (std.mem.eql(u8, entry.name, ".previous")) continue;

        const kind = (try source.statFile(io, entry.name, .{})).kind;
        switch (kind) {
            .directory => {
                const child_source = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ source_dir_path, entry.name });
                defer allocator.free(child_source);
                const child_dest = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dest_dir_path, entry.name });
                defer allocator.free(child_dest);
                try std.Io.Dir.cwd().createDirPath(io, child_dest);
                try copyTree(allocator, io, child_source, child_dest);
            },
            .file => try source.copyFile(entry.name, dest, entry.name, io, .{}),
            else => continue,
        }
    }
}

test "本地包来源可读取清单、计算摘要并复制目录" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const base = test_tmp ++ "/fh_source_test";
    const src_dir = base ++ "/src";
    const dest_dir = base ++ "/dest";
    defer std.Io.Dir.cwd().deleteTree(io, base) catch {};

    try std.Io.Dir.cwd().createDirPath(io, src_dir ++ "/ui");
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = src_dir ++ "/manifest.json",
        .data = "{\"id\":\"demo\",\"version\":\"1.0.0\",\"engines\":{\"freehand\":\">=0.2.0\"},\"requires\":{}}",
    });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = src_dir ++ "/ui/index.js", .data = "console.log('demo');" });

    const source = LocalSource{ .allocator = allocator, .io = io };
    var manifest = try source.readManifest(src_dir);
    defer manifest.deinit();
    try std.testing.expectEqualStrings("demo", manifest.id);

    const first = try source.directoryHash(src_dir);
    defer allocator.free(first);
    try std.testing.expectEqual(@as(usize, 64), first.len);

    try source.copyInto(src_dir, dest_dir);
    const second = try source.directoryHash(dest_dir);
    defer allocator.free(second);
    try std.testing.expectEqualStrings(first, second);
}
