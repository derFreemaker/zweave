const std = @import("std");
const builtin = @import("builtin");

const zttio = @import("zttio");
const uucode = @import("uucode");

const IndexT = @import("../common/index.zig").IndexT;
const Screen = @import("screen.zig");
const ScreenStore = @import("screen_store.zig");
const Segment = @import("segment.zig");
const Styling = @import("styling.zig").Styling;

pub const Cell = if (builtin.mode == .debug or builtin.mode == .safe) struct {
    pub const Index = IndexT(Cell, u32);

    content: Content = .empty,
    styling: ScreenStore.StylingHandle = .invalid,
    segment: ScreenStore.SegmentHandle = .invalid,

    pub fn eql(self: *const Cell, screen: *const Screen, other: *const Cell, other_screen: *const Screen) bool {
        if (!self.styling.eql(other.styling) or
            !self.segment.eql(other.segment) or
            self.content.kind() != other.content.kind())
        {
            return false;
        }

        switch (self.content.kind()) {
            .empty,
            .skipped,
            => return true,

            .cp => {
                return self.content.getCP() == other.content.getCP();
            },
            .shared => {
                if (screen.store == other_screen.store) {
                    return self.content.getShared().eql(other.content.getShared());
                }

                const self_content = screen.store.getStr(self.content.getShared()).*;
                const other_content = other_screen.store.getStr(other.content.getShared()).*;
                return std.mem.eql(u8, self_content, other_content);
            },
        }
    }

    pub const Kind = CellKind;
    pub const Content = CellContent;
} else packed struct {
    pub const Index = IndexT(Cell, u32);

    content: Content = .empty,
    styling: ScreenStore.StylingHandle = .invalid,
    segment: ScreenStore.SegmentHandle = .invalid,

    pub fn eql(self: *const Cell, screen: *const Screen, other: *const Cell, other_screen: *const Screen) bool {
        if (!self.styling.eql(other.styling) or
            !self.segment.eql(other.segment) or
            self.content.kind() != other.content.kind())
        {
            return false;
        }

        switch (self.content.kind()) {
            .empty,
            .skipped,
            => return true,

            .cp => {
                return self.content.getCP() == other.content.getCP();
            },
            .shared => {
                if (screen.store == other_screen.store) {
                    return self.content.getShared().eql(other.content.getShared());
                }

                const self_content = screen.store.getStr(self.content.getShared()).*;
                const other_content = other_screen.store.getStr(other.content.getShared()).*;
                return std.mem.eql(u8, self_content, other_content);
            },
        }
    }

    pub const Kind = CellKind;
    pub const Content = CellContent;
};

comptime {
    if (builtin.mode == .debug or builtin.mode == .safe) {
        std.debug.assert(@sizeOf(CellContent) == 16);
        std.debug.assert(@sizeOf(Cell) == 32);
    } else {
        std.debug.assert(@sizeOf(CellContent) == 4);
        std.debug.assert(@sizeOf(Cell) == 8);
    }
}

pub const CellKind = enum(u8) {
    shared = 0,
    cp = 1,
    skipped = 2,
    empty = 24,
};

pub const CellContent = if (builtin.mode == .debug or builtin.mode == .safe) struct {
    const Self = @This();

    data: union(CellKind) {
        shared: ScreenStore.StrHandle,
        cp: u21,
        skipped,
        empty,
    },

    pub const empty = Self{ .data = .empty };
    pub const skipped = Self{ .data = .skipped };

    pub inline fn kind(self: Self) CellKind {
        return std.meta.activeTag(self.data);
    }

    pub inline fn cp(value: u21) Self {
        return Self{
            .data = .{ .cp = value },
        };
    }

    pub inline fn shared(handle: ScreenStore.StrHandle) Self {
        return Self{
            .data = .{ .shared = handle },
        };
    }

    pub inline fn getCP(self: Self) u21 {
        return self.data.cp;
    }

    pub inline fn getShared(self: Self) ScreenStore.StrHandle {
        return self.data.shared;
    }

    pub inline fn calcWidth(self: Self, screen: *const Screen) u16 {
        return @intCast(blk: switch (self.kind()) {
            .empty => break :blk 1,
            // @TODO NOTE(freemaker): compiling with the 'wcwidth_standalone' field causes a compile issue
            // .cp => break :blk uucode.get(.wcwidth_standalone, self.getCP()),
            .cp => {
                var buf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(self.getCP(), &buf) catch unreachable;
                break :blk screen.strWidth(buf[0..len]);
            },
            .shared => {
                const str = screen.store.getStr(self.getShared()).*;
                break :blk screen.strWidth(str);
            },
            .skipped => break :blk 0,
        });
    }
} else packed struct(u24) {
    const Self = @This();

    raw: u24,

    const shared_bit: u24 = 1 << 23;
    const cp_bit: u24 = 1 << 22;
    const skipped_bit: u24 = 1 << 21;

    pub const empty = Self{ .raw = 0 };
    pub const skipped = Self{ .raw = skipped_bit };

    pub inline fn kind(self: Self) CellKind {
        return @fromBackingInt(@intCast(@clz(self.raw)));
    }

    pub inline fn cp(value: u21) Self {
        return Self{
            .raw = @as(u24, value) | cp_bit,
        };
    }

    pub inline fn shared(handle: ScreenStore.StrHandle) Self {
        return Self{
            .raw = @as(u24, handle.index.value()) | shared_bit,
        };
    }

    pub inline fn getCP(self: Self) u21 {
        std.debug.assert(self.kind() == .cp);
        return @truncate(self.raw);
    }

    pub inline fn getShared(self: Self) ScreenStore.StrHandle {
        std.debug.assert(self.kind() == .shared);
        const index: u23 = @truncate(self.raw);
        return ScreenStore.StrHandle{
            .index = .from(index),
            .generation = {},
        };
    }

    pub inline fn calcWidth(self: Self, screen: *const Screen) u16 {
        return @intCast(blk: switch (self.kind()) {
            .empty => break :blk 1,
            // @TODO NOTE(freemaker): compiling with the 'wcwidth_standalone' field causes a compile issue
            // .cp => break :blk uucode.get(.wcwidth_standalone, self.getCP()),
            .cp => {
                var buf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(self.getCP(), &buf) catch unreachable;
                break :blk screen.strWidth(buf[0..len]);
            },
            .shared => {
                const str = screen.store.getStr(self.getShared()).*;
                break :blk screen.strWidth(str);
            },
            .skipped => break :blk 0,
        });
    }
};

// pub const CONTENT_SHORT_STR_MAX_LENGTH = 7;
//
// pub const Content = union(enum) {
//     empty: void,
//     char: u8,
//     /// null terminated if not fully used
//     short: [CONTENT_SHORT_STR_MAX_LENGTH]u8,
//     shared: ScreenStore.StrHandle,
//     skipped: void,
//
//     pub inline fn readShort(self: *const Content) []const u8 {
//         std.debug.assert(self.* == .short);
//         const end = std.mem.indexOf(u8, &self.short, &.{0}) orelse CONTENT_SHORT_STR_MAX_LENGTH;
//         return self.short[0..end];
//     }
//
//     pub inline fn calcWidth(self: Content, screen: *const Screen) u16 {
//         return @intCast(blk: switch (self) {
//             .empty => break :blk 1,
//             .char => break :blk 1,
//             .short => break :blk screen.strWidth(self.readShort()),
//             .shared => |handle| {
//                 const str = screen.store.getStr(handle).*;
//                 break :blk screen.strWidth(str);
//             },
//             .skipped => break :blk 0,
//         });
//     }
//
//     pub fn from(str: []const u8) Content {
//         comptime std.debug.assert(CONTENT_SHORT_STR_MAX_LENGTH > 2);
//
//         return switch (str.len) {
//             0 => .empty,
//             1 => Content{ .char = str[0] },
//             2...CONTENT_SHORT_STR_MAX_LENGTH - 1 => {
//                 var buf: [CONTENT_SHORT_STR_MAX_LENGTH]u8 = undefined;
//                 buf[str.len] = 0;
//                 @memcpy(buf[0..str.len], str);
//
//                 return Content{ .short = buf };
//             },
//             CONTENT_SHORT_STR_MAX_LENGTH => {
//                 var buf: [CONTENT_SHORT_STR_MAX_LENGTH]u8 = undefined;
//                 @memcpy(&buf, str);
//
//                 return Content{ .short = buf };
//             },
//             else => {
//                 std.debug.panic("str ('{s}') len: {d} > max short length: {d}", .{ str, str.len, CONTENT_SHORT_STR_MAX_LENGTH });
//             },
//         };
//     }
// };
