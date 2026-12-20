const std = @import("std");
const builtin = @import("builtin");

const tracy = @import("tracy");
const zttio = @import("zttio");
pub const CursorShape = zttio.ctlseqs.Cursor.Shape;

const IndexT = @import("../common/index.zig").IndexT;
const Unicode = @import("../unicode.zig");
const Cell = @import("cell.zig").Cell;
const ScreenStore = @import("screen_store.zig");
const ScreenVec = @import("screen_vec.zig");
const Segment = @import("segment.zig");
const Styling = @import("styling.zig").Styling;
const View = @import("view.zig");

const Screen = @This();

allocator: std.mem.Allocator,

store: *ScreenStore,

buf: []align(32) Cell,

str_arena: std.heap.ArenaAllocator,

strs: std.ArrayList(ScreenStore.StrHandle),
styles: std.ArrayList(ScreenStore.StylingHandle),

size: ScreenVec,
width_method: Unicode.WidthMethod = .wcwidth,

cursor_pos: ScreenVec,
cursor_visible: bool,
cursor_shape: CursorShape,

// mouse_shape: zttio.Mouse.Shape = .default,

pub fn init(allocator: std.mem.Allocator, store: *ScreenStore, size: ScreenVec, width_method: Unicode.WidthMethod) std.mem.Allocator.Error!Screen {
    const buf: []align(32) Cell = try allocator.allocWithOptions(
        Cell,
        @as(u32, size.x) * @as(u32, size.y),
        std.mem.Alignment.@"32",
        null,
    );
    errdefer allocator.free(buf);
    @memset(buf, Cell{});

    const str_arena = std.heap.ArenaAllocator.init(allocator);
    var strs = try std.ArrayList(ScreenStore.StrHandle).initCapacity(allocator, 32);
    errdefer strs.deinit(allocator);

    var styles = try std.ArrayList(ScreenStore.StylingHandle).initCapacity(allocator, 64);
    errdefer styles.deinit(allocator);

    return Screen{
        .allocator = allocator,

        .store = store,

        .buf = buf,

        .str_arena = str_arena,
        .strs = strs,

        .styles = styles,

        .size = size,
        .width_method = width_method,

        .cursor_pos = .zero,
        .cursor_visible = false,
        .cursor_shape = .blinking_bar,
    };
}

pub fn deinit(self: *Screen) void {
    self.clear();

    self.allocator.free(self.buf);

    self.str_arena.deinit();
    self.strs.deinit(self.allocator);

    self.styles.deinit(self.allocator);
}

/// this doesn't clear any data leaving the buffer in an undefined state
pub fn resize(self: *Screen, new_size: ScreenVec) std.mem.Allocator.Error!void {
    if (self.size.x == new_size.x and self.size.y == new_size.y) {
        return;
    }

    self.size = new_size;

    const new_capacity: u32 = @as(u32, new_size.x) * @as(u32, new_size.y);
    if (new_capacity <= self.buf.len) {
        return;
    }

    if (self.allocator.resize(self.buf, new_capacity)) {
        self.buf.len = new_capacity;
    } else {
        self.allocator.free(self.buf);
        self.buf = try self.allocator.allocWithOptions(
            Cell,
            new_capacity,
            std.mem.Alignment.@"32",
            null,
        );
    }
}

pub fn clear(self: *Screen) void {
    const trace_zone = tracy.Zone.begin(.{
        .name = "[Screen]: clear",
        .src = @src(),
    });
    defer trace_zone.end();

    // we only clear what we need to
    const buf = self.buf[0..self.len()];
    if (comptime builtin.mode == .fast and builtin.cpu.arch.isX86() and builtin.cpu.has(.x86, .avx2)) {
        const mem = @import("../common/mem.zig");
        mem.zeroBuffer(std.mem.sliceAsBytes(buf));
    } else {
        @memset(buf, Cell{});
    }

    for (self.strs.items) |str_handle| {
        self.store.removeStr(str_handle);
    }
    self.strs.clearRetainingCapacity();
    _ = self.str_arena.reset(.{ .retain_with_limit = 1024 * 1024 });

    for (self.styles.items) |styling_handle| {
        self.store.removeStyling(styling_handle);
    }
    self.styles.clearRetainingCapacity();

    self.cursor_pos = .zero;
    self.cursor_shape = .blinking_bar;
    self.cursor_visible = false;
}

pub inline fn len(self: *const Screen) u32 {
    return @as(u32, self.size.x) * @as(u32, self.size.y);
}

pub inline fn strWidth(self: *const Screen, str: []const u8) usize {
    return Unicode.strWidth(str, self.width_method);
}

pub inline fn validCellIdx(self: *const Screen, cell_idx: Cell.Index) bool {
    return cell_idx.value() < self.len();
}

pub inline fn readCell(self: *const Screen, col: u16, row: u16) Cell {
    std.debug.assert(row < self.size.y);
    std.debug.assert(col < self.size.x);

    return self.buf[row * self.size.x + col];
}

/// the returned cell index is not guaranteed to be valid
pub inline fn getCellIndex(self: *const Screen, row: u16, col: u16) Cell.Index {
    std.debug.assert(row <= self.size.y);
    std.debug.assert(col <= self.size.x);

    const IntT = Cell.Index.UnderlyingT;
    const cell_idx = @as(IntT, row) * @as(IntT, self.size.x) + @as(IntT, col);
    return Cell.Index.from(cell_idx);
}

/// only lives for the current frame
pub fn addStr(self: *Screen, str: []const u8) std.mem.Allocator.Error!ScreenStore.StrHandle {
    // @TODO: dedupe string (unique custom hash? / HashMap?)

    const clone = try self.str_arena.allocator().dupe(u8, str);
    errdefer self.str_arena.allocator().free(clone);

    const handle = try self.store.addStr(clone);
    errdefer self.store.removeStr(handle);

    try self.strs.append(self.allocator, handle);
    errdefer _ = self.strs.pop();

    return handle;
}

pub inline fn getStr(self: *const Screen, handle: ScreenStore.StrHandle) *[]const u8 {
    return self.store.getStr(handle);
}

/// only lives for the current frame
pub fn addFrameStyling(self: *Screen, styling: Styling) std.mem.Allocator.Error!ScreenStore.StylingHandle {
    // @TODO: dedupe styling (unique custom hash? / HashMap?)

    const handle = try self.store.addStyling(styling);
    errdefer self.store.removeStyling(handle);

    try self.styles.append(self.allocator, handle);
    errdefer _ = self.styles.pop();

    return handle;
}

/// asserts that you are slicing inside the screen
pub fn view(self: *Screen, opts: View.Options) View {
    std.debug.assert(opts.pos.x <= self.size.x);
    std.debug.assert(opts.pos.y <= self.size.y);

    const size = if (opts.size) |size| size.min(self.size.sub(opts.pos)) else self.size.sub(opts.pos);

    return View{
        .screen = self,

        .pos = opts.pos,
        .size = size,
    };
}

pub fn diff(self: *const Screen, other: *const Screen) ScreenDiffIterator {
    return ScreenDiffIterator.init(self, other);
}

pub const ScreenDiffIterator = struct {
    first: *const Screen,
    second: *const Screen,

    idx: Cell.Index,
    end: Cell.Index,

    current_styling: ScreenStore.StylingHandle = .invalid,

    pub fn init(first: *const Screen, second: *const Screen) ScreenDiffIterator {
        std.debug.assert(first.len() == second.len());

        return ScreenDiffIterator{
            .first = first,
            .second = second,

            .idx = .from(0),
            .end = .from(first.len()),
        };
    }

    pub const CellDiff = struct {
        idx: Cell.Index,
        cell: *const Cell,
    };

    pub fn next(self: *ScreenDiffIterator) ?CellDiff {
        while (self.idx.value() < self.end.value()) {
            if (std.simd.suggestVectorLength([@sizeOf(Cell)]u8)) |length| {
                if (self.idx.value() + length < self.end.value()) {
                    const first_vec: @Vector(@sizeOf(Cell) * length, u8) = @as(*const [@sizeOf(Cell) * length]u8, @ptrCast(self.first.buf[self.idx.value() .. self.idx.value() + length].ptr)).*;
                    const second_vec: @Vector(@sizeOf(Cell) * length, u8) = @as(*const [@sizeOf(Cell) * length]u8, @ptrCast(self.second.buf[self.idx.value() .. self.idx.value() + length].ptr)).*;
                    const cells_are_same: bool = @reduce(.And, first_vec == second_vec);

                    // we have to check for any style change since the following cells might depend on them
                    const styling_mask_vec: @Vector(@sizeOf(Cell) * length, u8) = comptime blk: {
                        var mask: [@sizeOf(Cell)]u8 = @splat(0);

                        {
                            const styling_size = @sizeOf(@FieldType(Cell, "styling"));
                            const styling_offset = @offsetOf(Cell, "styling");
                            const offset: *[styling_size]u8 = mask[styling_offset..][0..styling_size];
                            offset.* = @splat(0xFF);
                        }

                        const masks: [length][@sizeOf(Cell)]u8 = @splat(mask);
                        break :blk @as(*const [@sizeOf(Cell) * length]u8, @ptrCast(&masks)).*;
                    };
                    const styling_vec: @Vector(@sizeOf(Cell) * length, u8) = blk: {
                        var mask: [@sizeOf(Cell)]u8 = @splat(0);

                        {
                            const styling_size = @sizeOf(@FieldType(Cell, "styling"));
                            const styling_offset = @offsetOf(Cell, "styling");
                            const offset: *[styling_size]u8 = mask[styling_offset..][0..styling_size];
                            const cell_styling_offset: *ScreenStore.StylingHandle = @ptrCast(@alignCast(offset));
                            cell_styling_offset.* = self.current_styling;
                        }

                        const masks: [length][@sizeOf(Cell)]u8 = @splat(mask);
                        break :blk @as(*const [@sizeOf(Cell) * length]u8, @ptrCast(&masks)).*;
                    };
                    const first_styling_vec = first_vec & styling_mask_vec;
                    const styling_same = @reduce(.And, first_styling_vec == styling_vec);

                    if (cells_are_same and styling_same) {
                        self.idx.inc(length);
                        continue;
                    }
                }
            }

            defer self.idx.inc(1);

            const first = &self.first.buf[self.idx.value()];
            const second = &self.second.buf[self.idx.value()];
            // we have to check for any style change since the following cells might depend on them
            if (first.eql(self.first, second, self.second) and
                self.current_styling.eql(second.styling))
            {
                continue;
            }
            self.current_styling = second.styling;

            return CellDiff{
                .idx = self.idx,
                .cell = second,
            };
        }

        return null;
    }
};
