//! SplitMix64. The whole tank is replayable from this one integer.

pub const Rng = struct {
    s: u64,

    pub fn next(self: *Rng) u64 {
        self.s +%= 0x9E3779B97F4A7C15;
        var z = self.s;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }

    pub fn int(self: *Rng, n: usize) usize {
        if (n <= 1) return 0;
        return @intCast(self.next() % @as(u64, n));
    }

    pub fn unit(self: *Rng) f32 {
        return @as(f32, @floatFromInt(self.next() >> 40)) / 16777216.0;
    }

    pub fn gaussian(self: *Rng) f32 {
        var draw = self.unit();
        if (draw < 1e-7) draw = 1e-7;
        const draw2 = self.unit();
        const r = @sqrt(-2.0 * @log(draw));
        const theta = 6.28318530718 * draw2;
        return r * @cos(theta);
    }

    pub fn chance(self: *Rng, p: f32) bool {
        return self.unit() < p;
    }
};
