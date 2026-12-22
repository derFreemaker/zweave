// kind of does the worst case possible for the TUI architecture

const std = @import("std");
const builtin = @import("builtin");

const tracy = @import("tracy");
const zweave = @import("zweave");
const zttio = zweave.zttio;

const Block = struct {
    frame_parity: bool = false,

    pub fn element(self: *Block) zweave.Element.Interface {
        return .{ .ptr = self, .vtable = &.{
            .draw = draw,

            .computeLayout = computeLayout,
            .onEvent = null,
        } };
    }

    fn computeLayout(self_ctx: zweave.Element.SelfContext, ctx: *const zweave.Element.ComputeLayoutContext) zweave.Element.ComputeLayoutError!zweave.ScreenVec {
        _ = self_ctx;
        return ctx.viewport_size;
    }

    fn draw(self_ctx: zweave.Element.SelfContext, ctx: *const zweave.Element.DrawContext) zweave.Element.DrawError!void {
        const self = self_ctx.get(Block);
        const view = &ctx.view;

        const styling_a = zttio.ctlseqs.Styling{
            .fg = .rgb(.{ .r = 255, .g = 0, .b = 0 }),
            .bg = .normal(.black),
            .thickness = .bold,
            .attrs = .{ .italic = .set },
            .underline = .{ .style = .single },
        };
        const styling_b = zttio.ctlseqs.Styling{
            .fg = .rgb(.{ .r = 0, .g = 255, .b = 0 }),
            .bg = .normal(.bright_blue),
            .thickness = .dim,
            .attrs = .{ .strikethrough = .set },
            .underline = .{ .style = .curly },
        };
        var style_parity = false;

        for (0..view.size.y) |y| {
            for (0..view.size.x) |x| {
                const styling_handle = view.screen.addFrameStyling(if (style_parity) styling_a else styling_b) catch @panic("OOM");
                _ = view.writeCell(@intCast(y), @intCast(x), .cp(if (self.frame_parity) 'x' else 'y'), .{
                    .styling = styling_handle,
                });
                style_parity = !style_parity;
            }
        }
        self.frame_parity = !self.frame_parity;
    }
};

pub fn main(init: std.process.Init) !u8 {
    if (comptime builtin.os.tag != .windows) zttio.SigwinchHandling.setSignalHandler();
    defer if (comptime builtin.os.tag != .windows) zttio.SigwinchHandling.resetSignalHandler();

    const allocator = init.gpa;

    var trace_event_allocator = tracy.Allocator{
        .pool_name = "[terminal]: event_allocator",
        .parent = allocator,
    };
    const event_allocator = trace_event_allocator.allocator();

    const stdin_buf = try allocator.alloc(u8, 1024);
    defer allocator.free(stdin_buf);

    const stdout_buf = try allocator.alloc(u8, 1024 * 1024 * 1024);
    defer allocator.free(stdout_buf);

    var adapter = try zttio.Adapters.NativeAdapter.init(init.io, .stdin(), stdin_buf, .stdout(), stdout_buf);
    if (comptime builtin.os.tag != .windows) try zttio.SigwinchHandling.notifyWinsize(adapter.getSigWinchHook());
    defer if (comptime builtin.os.tag != .windows) zttio.SigwinchHandling.removeNotifyWinsize(&adapter);

    // var reader = std.Io.File.stdin().readerStreaming(init.io, stdin_buf);
    // var writer = std.Io.File.stdout().writerStreaming(init.io, stdout_buf);
    // var adapter = zttio.Adapters.PipeAdater.init(&reader.interface, &writer.interface, .{
    //     .cols = 80,
    //     .rows = 40,
    //     .x_pixel = 0,
    //     .y_pixel = 0,
    // });

    var tty = try zttio.Tty.init(
        allocator,
        event_allocator,
        adapter.adapter(),
        .{
            .caps = try zttio.TerminalCapabilities.query(init.io, init.environ_map, adapter.adapter(), .fromMilliseconds(100)),
        },
    );
    global_tty = &tty;
    defer {
        global_tty = null;
        tty.deinit();
    }

    const tty_winsize = tty.getWinsize();
    const screen_size = zweave.ScreenVec{
        .x = tty_winsize.cols,
        .y = tty_winsize.rows,
    };
    var engine = try zweave.Engine.init(allocator, tty.writer, tty.opts.caps.unicode_width_method, screen_size);
    defer engine.deinit();

    try tty.enableAlternativeScreen();
    try tty.resetScreen();
    defer tty.disableAlternativeScreen() catch {};
    try tty.hideCursor();
    try tty.flush();

    var block = Block{};
    const block_handle = try engine.tree.create(block.element());
    defer engine.tree.destroy(block_handle);

    engine.tree.addChildren(engine.root, &.{block_handle});

    while (true) {
        var event = try tty.nextEvent(init.io, .none);
        defer event.deinit(event_allocator);

        tracy.frameMarkStart("main");
        defer tracy.frameMarkEnd("main");
        defer tracy.frameMark(null);

        const trace_zone = tracy.Zone.begin(.{
            .name = "main_loop",
            .src = @src(),
        });
        defer trace_zone.end();

        var consumed = false;
        const Key = @import("zttio").Key;
        switch (event) {
            .key_press => |key_press| {
                consumed = true;

                switch (key_press.switchable()) {
                    Key.matches(.c, .{ .ctrl = true }) => {
                        break;
                    },
                    Key.matches(.f1, .{}) => {
                        engine.showStats(null);
                    },
                    Key.matches(.f2, .{}) => {
                        engine.showDebugTree(null);
                    },
                    else => {
                        consumed = false;
                    },
                }
            },

            .winsize => |winsize| {
                try engine.resize(.{ .x = winsize.cols, .y = winsize.rows });
            },
            else => {},
        }

        if (!consumed) {
            if (zweave.Event.from(event)) |zweave_event| {
                try engine.dispatchEvent(&zweave_event);
            }
        }

        try engine.renderNextFrame(init.io);
    }

    return 0;
}

var global_tty: ?*zttio.Tty = null;

pub const panic = std.debug.FullPanic(testPanic);
pub fn testPanic(msg: []const u8, ret_addr: ?usize) noreturn {
    if (global_tty) |tty| {
        tty.deinit();
    }

    std.debug.defaultPanic(msg, ret_addr);
}
