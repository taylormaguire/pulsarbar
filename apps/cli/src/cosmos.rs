use ratatui::{
    buffer::Buffer,
    layout::Rect,
    style::{Color, Modifier, Style},
};
use std::{
    cell::RefCell,
    f64::consts::{PI, TAU},
};

pub const VOID: Color = Color::Rgb(5, 7, 13);
pub const CARD_BG: Color = Color::Rgb(10, 14, 24);
pub const CARD_ACTIVE_BG: Color = Color::Rgb(14, 20, 35);
pub const DECK: Color = Color::Rgb(9, 13, 23);
pub const BORDER: Color = Color::Rgb(32, 45, 70);
pub const RULE: Color = Color::Rgb(24, 34, 54);
pub const INK: Color = Color::Rgb(244, 246, 250);
pub const SILVER: Color = Color::Rgb(192, 205, 228);
pub const DIM: Color = Color::Rgb(128, 145, 175);
pub const TRACK: Color = Color::Rgb(46, 59, 84);

pub const BLUE: Color = Color::Rgb(116, 184, 255);
pub const PULSAR_BLUE: Color = Color::Rgb(79, 142, 247);
pub const VIOLET: Color = Color::Rgb(176, 148, 255);
pub const CORAL: Color = Color::Rgb(246, 147, 111);
pub const AMBER: Color = Color::Rgb(255, 188, 86);
pub const RED: Color = Color::Rgb(255, 118, 128);
pub const MINT: Color = Color::Rgb(86, 224, 182);

const STAR_TINTS: [Color; 5] = [
    Color::Rgb(244, 246, 250),
    Color::Rgb(199, 220, 255),
    Color::Rgb(228, 216, 255),
    Color::Rgb(255, 217, 199),
    Color::Rgb(185, 244, 228),
];

const RING_STOPS: [Color; 4] = [
    Color::Rgb(242, 134, 98),
    Color::Rgb(255, 186, 76),
    Color::Rgb(96, 170, 255),
    Color::Rgb(180, 150, 255),
];

pub fn rgb_parts(c: Color) -> (u8, u8, u8) {
    match c {
        Color::Rgb(r, g, b) => (r, g, b),
        _ => (244, 246, 250),
    }
}

pub fn blend(a: Color, b: Color, t: f64) -> Color {
    let t = t.clamp(0.0, 1.0);
    let (ar, ag, ab) = rgb_parts(a);
    let (br, bg, bb) = rgb_parts(b);
    let mix = |x: u8, y: u8| ((x as f64) * (1.0 - t) + (y as f64) * t).round() as u8;
    Color::Rgb(mix(ar, br), mix(ag, bg), mix(ab, bb))
}

fn ring_gradient(phase: f64) -> Color {
    let p = phase.rem_euclid(1.0) * RING_STOPS.len() as f64;
    let i = p.floor() as usize % RING_STOPS.len();
    let j = (i + 1) % RING_STOPS.len();
    blend(RING_STOPS[i], RING_STOPS[j], p.fract())
}

fn hash2d(x: u32, y: u32) -> u32 {
    let mut h = x
        .wrapping_mul(374_761_393)
        .wrapping_add(y.wrapping_mul(668_265_263));
    h = (h ^ (h >> 13)).wrapping_mul(1_274_126_177);
    h ^ (h >> 16)
}

struct HeroNebulaCache {
    width: u16,
    height: u16,
    logo_cx_bits: u64,
    logo_cy_bits: u64,
    /// Precomputed static (violet+coral base color, blue spatial weight) per hero cell.
    cells: Vec<(Color, f64)>,
}

struct DeepSpaceCache {
    width: u16,
    height: u16,
    colors: Vec<Color>,
}

thread_local! {
    static HERO_NEBULA_CACHE: RefCell<HeroNebulaCache> = const {
        RefCell::new(HeroNebulaCache {
            width: 0,
            height: 0,
            logo_cx_bits: 0,
            logo_cy_bits: 0,
            cells: Vec::new(),
        })
    };
    static DEEP_SPACE_CACHE: RefCell<DeepSpaceCache> = const {
        RefCell::new(DeepSpaceCache {
            width: 0,
            height: 0,
            colors: Vec::new(),
        })
    };
    static BRAILLE_CANVAS: RefCell<BrailleCanvas> = const {
        RefCell::new(BrailleCanvas {
            cols: 0,
            rows: 0,
            px_w: 0,
            px_h: 0,
            bits: Vec::new(),
            weight: Vec::new(),
            r_sum: Vec::new(),
            g_sum: Vec::new(),
            b_sum: Vec::new(),
            peak: Vec::new(),
            peak_color: Vec::new(),
        })
    };
}

/// Paint the full-screen deep-space void and subtle ambient twinkling stars.
pub fn paint_deep_space(
    buf: &mut Buffer,
    area: Rect,
    skip_top: u16,
    anim_ms: u64,
    mono: bool,
) {
    let start_y = area.y.saturating_add(skip_top.min(area.height));
    if mono {
        for y in start_y..area.y + area.height {
            for x in area.x..area.x + area.width {
                buf[(x, y)].set_symbol(" ").set_style(Style::default());
            }
        }
        return;
    }
    let t = anim_ms as f64 * 0.001;
    let w = area.width as usize;
    DEEP_SPACE_CACHE.with(|cell| {
        let mut cache = cell.borrow_mut();
        if cache.width != area.width || cache.height != area.height {
            let total = (area.width as usize).saturating_mul(area.height as usize);
            cache.colors.clear();
            cache.colors.reserve(total);
            let inv_w = 1.0 / area.width.max(1) as f64;
            let inv_h = 1.0 / area.height.max(1) as f64;
            for ry in 0..area.height {
                let ny = ry as f64 * inv_h;
                let ny_b = (ny - 0.14).powi(2) * 5.2;
                let ny_v = (ny - 0.58).powi(2) * 4.6;
                for rx in 0..area.width {
                    let nx = rx as f64 * inv_w;
                    let blue = (-((nx - 0.50).powi(2) * 4.2 + ny_b)).exp() * 0.055;
                    let violet = (-((nx - 0.88).powi(2) * 5.8 + ny_v)).exp() * 0.045;
                    cache
                        .colors
                        .push(blend(blend(VOID, PULSAR_BLUE, blue), VIOLET, violet));
                }
            }
            cache.width = area.width;
            cache.height = area.height;
        }
        for y in start_y..area.y + area.height {
            let row_offset = (y - area.y) as usize * w;
            for x in area.x..area.x + area.width {
                let bg = cache.colors[row_offset + (x - area.x) as usize];
                let cell = &mut buf[(x, y)];
                cell.set_symbol(" ").set_style(Style::default().bg(bg));

                // Calm, subtle ambient deep-space stars outside cards.
                let h = hash2d(x as u32 + 17, y as u32 + 31);
                if h.is_multiple_of(43) {
                    let phase = ((h >> 8) & 0x3ff) as f64 / 1024.0 * TAU;
                    let speed = 0.55 + (((h >> 18) & 0x3f) as f64 / 64.0) * 1.15;
                    let twinkle = 0.5 + 0.5 * (t * speed + phase).sin();
                    let bright = (h >> 24).is_multiple_of(8);
                    let alpha = if bright {
                        0.24 + 0.38 * twinkle
                    } else {
                        0.13 + 0.24 * twinkle
                    };
                    let tint = STAR_TINTS[(h as usize / 43) % STAR_TINTS.len()];
                    let sym = if bright && twinkle > 0.80 {
                        "✧"
                    } else if bright {
                        "⋆"
                    } else if h.is_multiple_of(2) {
                        "·"
                    } else {
                        "⋅"
                    };
                    cell.set_symbol(sym)
                        .set_style(Style::default().fg(blend(bg, tint, alpha)).bg(bg));
                }
            }
        }
    });
}

/// Paint the hero banner's nebula sky, multi-layered twinkling stars, and occasional shooting star.
pub fn paint_hero_sky(
    buf: &mut Buffer,
    area: Rect,
    logo_cx: f64,
    logo_cy: f64,
    anim_ms: u64,
    mono: bool,
) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let t = anim_ms as f64 * 0.001;
    let pulse = 0.88 + 0.12 * (t * 1.35).sin();
    let w = area.width as usize;

    HERO_NEBULA_CACHE.with(|cell| {
        let mut cache = cell.borrow_mut();
        let cx_bits = logo_cx.to_bits();
        let cy_bits = logo_cy.to_bits();
        if !mono
            && (cache.width != area.width
                || cache.height != area.height
                || cache.logo_cx_bits != cx_bits
                || cache.logo_cy_bits != cy_bits)
        {
            let total = (area.width as usize).saturating_mul(area.height as usize);
            cache.cells.clear();
            cache.cells.reserve(total);
            let wf = area.width.max(1) as f64;
            let hf = (area.height.max(1) as f64) * 2.1;
            let denom_h = area.height.saturating_sub(1).max(1) as f64;
            for ry in 0..area.height {
                let rel_y = ry as f64;
                let fy = rel_y * 2.1;
                let v_frac = rel_y / denom_h;
                let bottom_fade = (1.0 - (v_frac - 0.58).max(0.0) / 0.42).clamp(0.0, 1.0);
                let vertical_env = bottom_fade * bottom_fade * (3.0 - 2.0 * bottom_fade);
                let dy = fy - logo_cy * 2.1;
                let vy = fy - hf * 0.30;
                let cy = fy - hf * 0.55;
                let blue_env = 0.25 * (0.35 + 0.65 * vertical_env);
                for rx in 0..area.width {
                    let fx = rx as f64;
                    let dx = fx - logo_cx;
                    let blue_w = (-(dx * dx + dy * dy) / (15.5 * 15.5)).exp() * blue_env;
                    let vx = fx - wf * 0.78;
                    let violet_glow =
                        (-(vx * vx + vy * vy) / (26.0 * 26.0)).exp() * 0.11 * vertical_env;
                    let cx = fx - wf * 0.38;
                    let coral_glow =
                        (-(cx * cx + cy * cy) / (22.0 * 22.0)).exp() * 0.045 * vertical_env;
                    let base = blend(blend(VOID, VIOLET, violet_glow), CORAL, coral_glow);
                    cache.cells.push((base, blue_w));
                }
            }
            cache.width = area.width;
            cache.height = area.height;
            cache.logo_cx_bits = cx_bits;
            cache.logo_cy_bits = cy_bits;
        }

        for y in area.y..area.y + area.height {
            let row_offset = (y - area.y) as usize * w;
            for x in area.x..area.x + area.width {
                let cell = &mut buf[(x, y)];
                if mono {
                    cell.set_symbol(" ").set_style(Style::default());
                    continue;
                }
                let (base, blue_w) = cache.cells[row_offset + (x - area.x) as usize];
                let bg = blend(base, PULSAR_BLUE, blue_w * pulse);
                cell.set_symbol(" ").set_style(Style::default().bg(bg));

                // Keep a clean dark halo right around the Pulsar emblem so the emblem pops crisply.
                let dx = x.saturating_sub(area.x) as f64 - logo_cx;
                let dy = (y.saturating_sub(area.y) as f64 - logo_cy) * 2.0;
                if dx * dx + dy * dy < 156.25 {
                    continue;
                }

                let h = hash2d(x as u32 + 91, y as u32 + 13);
                if h.is_multiple_of(16) {
                    let phase = ((h >> 6) & 0x3ff) as f64 / 1024.0 * TAU;
                    let speed = 0.75 + (((h >> 16) & 0x3f) as f64 / 64.0) * 1.6;
                    let twinkle = 0.5 + 0.5 * (t * speed + phase).sin();
                    let tier = (h >> 22) % 11;
                    let tint = STAR_TINTS[(h as usize / 16) % STAR_TINTS.len()];
                    let (sym, alpha) = match tier {
                        0 if twinkle > 0.74 => ("✦", 0.62 + 0.36 * twinkle),
                        0 | 1 if twinkle > 0.42 => ("✧", 0.44 + 0.38 * twinkle),
                        2 | 3 => ("⋆", 0.30 + 0.36 * twinkle),
                        4 | 5 => ("∘", 0.22 + 0.26 * twinkle),
                        _ => (
                            if h.is_multiple_of(2) { "·" } else { "⋅" },
                            0.18 + 0.28 * twinkle,
                        ),
                    };
                    cell.set_symbol(sym)
                        .set_style(Style::default().fg(blend(bg, tint, alpha)).bg(bg));
                }
            }
        }
    });

    // Occasional graceful shooting star across the upper-right sky every ~7.5 seconds.
    if !mono && area.width >= 60 && area.height >= 4 {
        let cycle = 7.5;
        let phase = t.rem_euclid(cycle);
        let duration = 0.90;
        if phase < duration {
            let p = phase / duration;
            let travel = (area.width as f64 * 0.28).min(28.0);
            let start_x = area.x as f64 + area.width as f64 * 0.54;
            let head_x = start_x + p * travel;
            let head_y = area.y as f64 + p * 1.1;
            let fade = (p * PI).sin();
            for step in 0..6 {
                let sx = (head_x - step as f64 * 1.35).round() as i32;
                let sy = (head_y - step as f64 * 0.20).round() as i32;
                if sx >= area.x as i32
                    && sx < (area.x + area.width) as i32
                    && sy >= area.y as i32
                    && sy < (area.y + area.height) as i32
                {
                    let intensity = fade * (1.0 - step as f64 / 6.0);
                    if intensity > 0.08 {
                        let ux = sx as u16;
                        let uy = sy as u16;
                        let bg = buf[(ux, uy)].bg;
                        let sym = match step {
                            0 => "✦",
                            1 => "━",
                            2 | 3 => "─",
                            4 => "·",
                            _ => "⋅",
                        };
                        let tint = if step == 0 { INK } else { BLUE };
                        buf[(ux, uy)]
                            .set_symbol(sym)
                            .set_style(Style::default().fg(blend(bg, tint, intensity)).bg(bg));
                    }
                }
            }
        }
    }
}

struct BrailleCanvas {
    cols: usize,
    rows: usize,
    px_w: usize,
    px_h: usize,
    bits: Vec<u8>,
    weight: Vec<f64>,
    r_sum: Vec<f64>,
    g_sum: Vec<f64>,
    b_sum: Vec<f64>,
    peak: Vec<f64>,
    peak_color: Vec<Color>,
}

impl BrailleCanvas {
    fn reset(&mut self, cols: usize, rows: usize) {
        let cells = cols * rows;
        self.cols = cols;
        self.rows = rows;
        self.px_w = cols * 2;
        self.px_h = rows * 4;
        self.bits.resize(cells, 0);
        self.bits.fill(0);
        self.weight.resize(cells, 0.0);
        self.weight.fill(0.0);
        self.r_sum.resize(cells, 0.0);
        self.r_sum.fill(0.0);
        self.g_sum.resize(cells, 0.0);
        self.g_sum.fill(0.0);
        self.b_sum.resize(cells, 0.0);
        self.b_sum.fill(0.0);
        self.peak.resize(cells, 0.0);
        self.peak.fill(0.0);
        self.peak_color.resize(cells, INK);
        self.peak_color.fill(INK);
    }

    fn plot(&mut self, px: f64, py: f64, intensity: f64, color: Color) {
        if intensity <= 0.06 {
            return;
        }
        let ix = px.round() as isize;
        let iy = py.round() as isize;
        if ix < 0 || iy < 0 || ix >= self.px_w as isize || iy >= self.px_h as isize {
            return;
        }
        let ux = ix as usize;
        let uy = iy as usize;
        let col = ux / 2;
        let row = uy / 4;
        let idx = row * self.cols + col;
        let dx = ux % 2;
        let dy = uy % 4;
        let bit = match (dx, dy) {
            (0, 0) => 0x01,
            (0, 1) => 0x02,
            (0, 2) => 0x04,
            (0, 3) => 0x40,
            (1, 0) => 0x08,
            (1, 1) => 0x10,
            (1, 2) => 0x20,
            (1, 3) => 0x80,
            _ => 0,
        };
        self.bits[idx] |= bit;
        let (r, g, b) = rgb_parts(color);
        let w = intensity * intensity;
        self.weight[idx] += w;
        self.r_sum[idx] += r as f64 * w;
        self.g_sum[idx] += g as f64 * w;
        self.b_sum[idx] += b as f64 * w;
        if intensity >= self.peak[idx] {
            self.peak[idx] = intensity;
            self.peak_color[idx] = color;
        }
    }

    fn render_to(&self, buf: &mut Buffer, area: Rect, mono: bool) {
        for row in 0..self.rows {
            let y = area.y + row as u16;
            if y >= area.y + area.height {
                break;
            }
            for col in 0..self.cols {
                let x = area.x + col as u16;
                if x >= area.x + area.width {
                    break;
                }
                let idx = row * self.cols + col;
                let mask = self.bits[idx];
                if mask == 0 {
                    continue;
                }
                let ch = char::from_u32(0x2800 + mask as u32).unwrap_or(' ');
                let mut sym = [0u8; 4];
                let s = ch.encode_utf8(&mut sym);
                if mono {
                    buf[(x, y)].set_symbol(s).set_style(Style::default());
                    continue;
                }
                let bg = buf[(x, y)].bg;
                let w = self.weight[idx].max(1e-6);
                let avg = Color::Rgb(
                    (self.r_sum[idx] / w).round().clamp(0.0, 255.0) as u8,
                    (self.g_sum[idx] / w).round().clamp(0.0, 255.0) as u8,
                    (self.b_sum[idx] / w).round().clamp(0.0, 255.0) as u8,
                );
                let raw = blend(avg, self.peak_color[idx], 0.60);
                let fg = blend(bg, raw, self.peak[idx].clamp(0.32, 1.0));
                let mut style = Style::default().fg(fg).bg(bg);
                if self.peak[idx] > 0.90 {
                    style = style.add_modifier(Modifier::BOLD);
                }
                buf[(x, y)].set_symbol(s).set_style(style);
            }
        }
    }
}

/// Sculptural, crisp animated Braille Pulsar emblem faithful to pulsarbar-logo.svg.
pub fn paint_pulsar_emblem(
    buf: &mut Buffer,
    emblem: Rect,
    _sky: Rect,
    anim_ms: u64,
    refreshing: bool,
    mono: bool,
) {
    if emblem.width < 10 || emblem.height < 4 {
        return;
    }
    let speed = if refreshing { 2.3 } else { 1.0 };
    let t = anim_ms as f64 * 0.001 * speed;
    let cols = emblem.width as usize;
    let rows = emblem.height as usize;
    BRAILLE_CANVAS.with(|cell| {
        let mut canvas = cell.borrow_mut();
        canvas.reset(cols, rows);

        let px_w = canvas.px_w as f64;
        let px_h = canvas.px_h as f64;
        let cx = (px_w - 1.0) * 0.5;
        let cy = (px_h - 1.0) * 0.5;
        // Fit cleanly inside the canvas with breathing margin so orbits and jets never hug edges.
        let half_h = (px_h - 3.5) * 0.5;
        let half_w = (px_w - 3.0) * 0.5;
        let outer_r = half_h.min(half_w * 0.68).max(5.0);

        // 1. Delicate sparse outer dashed orbital ring (slowly rotating, clean negative space).
        let dash_rot = t * 0.22;
        let sweep_a = (t * 0.85 - PI * 0.5).rem_euclid(TAU);
        let outer_steps = 96;
        for i in 0..outer_steps {
            let a = i as f64 / outer_steps as f64 * TAU;
            let dashed = ((a + dash_rot) * 12.0 / TAU).fract() < 0.36;
            let diff = (sweep_a - a).rem_euclid(TAU);
            let in_sweep = diff < 0.72;
            if dashed || in_sweep {
                let boost = if in_sweep {
                    (1.0 - diff / 0.72).powf(2.0) * 0.56
                } else {
                    0.0
                };
                let color = if in_sweep {
                    blend(Color::Rgb(96, 122, 164), BLUE, boost / 0.56)
                } else {
                    Color::Rgb(88, 108, 144)
                };
                let intensity = if in_sweep { 0.44 + boost } else { 0.40 };
                canvas.plot(
                    cx + a.cos() * outer_r,
                    cy + a.sin() * outer_r,
                    intensity,
                    color,
                );
            }
        }

        // 2. Tilted 3D accretion ellipse — iconic PULSARBAR signature (-30 deg).
        let tilt = -0.52 + 0.045 * (t * 0.65).sin();
        let (sin_t, cos_t) = tilt.sin_cos();
        let rx = (outer_r * 1.42).min(half_w * 0.94);
        let ry = outer_r * 0.48;
        let pearl_a = (t * 1.55).rem_euclid(TAU);

        let plot_ellipse = |canvas: &mut BrailleCanvas, front_pass: bool| {
            let steps = 150;
            for i in 0..steps {
                let theta = i as f64 / steps as f64 * TAU;
                let is_front = theta.sin() >= 0.0;
                if is_front != front_pass {
                    continue;
                }
                let lx = rx * theta.cos();
                let ly = ry * theta.sin();
                let px = cx + lx * cos_t - ly * sin_t;
                let py = cy + lx * sin_t + ly * cos_t;

                // Smooth 4-color brand gradient flowing around the ellipse.
                let grad = ring_gradient(theta / TAU + t * 0.12);
                let delta = ((theta - pearl_a + PI).rem_euclid(TAU) - PI).abs();
                let pearl = (-delta * delta / 0.14).exp();
                let color = blend(grad, INK, pearl * 0.62);
                let base = if front_pass { 0.90 } else { 0.42 };
                canvas.plot(px, py, (base + pearl * 0.18).min(1.0), color);
            }
        };

        // Back arc behind core
        plot_ellipse(&mut canvas, false);

        // 3. Clean relativistic polar jets emerging perpendicular to the accretion disk.
        let jet_angle = tilt + PI * 0.5 + 0.05 * (t * 1.05).sin();
        let (sin_j, cos_j) = jet_angle.sin_cos();
        let beacon = 0.72 + 0.28 * (t * 2.1).sin().powi(2);
        let inner_halo_r = (outer_r * 0.42).max(3.6);
        let jet_max = (outer_r * 0.98).min(half_h * 0.96);
        for dir in [-1.0_f64, 1.0_f64] {
            let steps = 18;
            for s in 0..=steps {
                let frac = s as f64 / steps as f64;
                let r = inner_halo_r * 0.78 + frac * (jet_max - inner_halo_r * 0.78);
                let wave = 0.55 + 0.45 * (frac * 4.2 - t * 4.4).sin();
                let env = (1.0 - frac * 0.65) * beacon * wave;
                if env < 0.20 {
                    continue;
                }
                let px = cx + dir * cos_j * r;
                let py = cy + dir * sin_j * r;
                let pole_tint = if dir > 0.0 { BLUE } else { MINT };
                let color = blend(INK, pole_tint, (frac * 1.15).clamp(0.0, 1.0));
                canvas.plot(px, py, (0.42 + env * 0.58).min(1.0), color);
            }
        }

        // 4. Clean inner Pulsar Blue halo ring with dark breathing gap around the white core.
        let halo_r = inner_halo_r * (0.96 + 0.06 * (t * 2.1).sin());
        for i in 0..40 {
            let a = i as f64 / 40.0 * TAU;
            let shimmer = 0.55 + 0.30 * (t * 2.1 + a * 2.0).sin();
            canvas.plot(
                cx + a.cos() * halo_r,
                cy + a.sin() * halo_r,
                shimmer,
                PULSAR_BLUE,
            );
        }

        // 5. Pure white-hot Neutron Star Core (clean solid dot cluster).
        let core_r = (outer_r * 0.19).clamp(1.6, 2.5);
        let span = core_r.ceil() as isize;
        for dy in -span..=span {
            for dx in -span..=span {
                let d = ((dx * dx + dy * dy) as f64).sqrt();
                if d <= core_r {
                    let c = blend(INK, BLUE, (d / core_r) * 0.18);
                    canvas.plot(cx + dx as f64, cy + dy as f64, 1.0, c);
                }
            }
        }

        // Front arc passes crisply across the front of the core!
        plot_ellipse(&mut canvas, true);

        // 6. Two crisp provider telemetry moons on the outer orbital track.
        for (spd, offset, color) in [(0.58, 0.5, CORAL), (-0.42, 3.6, MINT)] {
            let a = offset + t * spd;
            let nx = cx + a.cos() * outer_r;
            let ny = cy + a.sin() * outer_r;
            canvas.plot(nx, ny, 1.0, blend(color, INK, 0.32));
            let ta = a - spd.signum() * 0.09;
            canvas.plot(cx + ta.cos() * outer_r, cy + ta.sin() * outer_r, 0.55, color);
        }

        // Crisp bright orbiting photon pearl on the tilted ring.
        let lx = rx * pearl_a.cos();
        let ly = ry * pearl_a.sin();
        let sx = cx + lx * cos_t - ly * sin_t;
        let sy = cy + lx * sin_t + ly * cos_t;
        canvas.plot(sx, sy, 1.0, INK);
        canvas.plot(sx + 0.7, sy, 0.95, AMBER);

        canvas.render_to(buf, emblem, mono);
    });
}

/// Subtle glowing horizon line with a smooth traveling pulsar light sweep.
pub fn paint_horizon(
    buf: &mut Buffer,
    y: u16,
    x0: u16,
    width: u16,
    anim_ms: u64,
    accent: Color,
    mono: bool,
) {
    if width == 0 {
        return;
    }
    let t = anim_ms as f64 * 0.001;
    let sweep = ((t * 0.22).rem_euclid(1.0)) * (width as f64 + 16.0) - 8.0;
    for i in 0..width {
        let x = x0 + i;
        if mono {
            buf[(x, y)].set_symbol("─").set_style(Style::default());
            continue;
        }
        let d = (i as f64 - sweep).abs();
        let glow = (-(d * d) / 28.0).exp();
        let p = i as f64 / width.max(1) as f64;
        let edge_fade = (p * PI).sin().powf(0.35);
        let base = blend(VOID, BORDER, 0.45 + 0.55 * edge_fade);
        let fg = blend(base, blend(accent, INK, glow * 0.45), glow * 0.90);
        let sym = if glow > 0.62 { "━" } else { "─" };
        let bg = buf[(x, y)].bg;
        buf[(x, y)]
            .set_symbol(sym)
            .set_style(Style::default().fg(fg).bg(bg));
    }
}

pub fn pulsar_mini_glyph(anim_ms: u64) -> &'static str {
    const FRAMES: [&str; 8] = ["✦", "✧", "⋆", "∘", "⋆", "✧", "✦", "◈"];
    FRAMES[((anim_ms / 180) as usize) % FRAMES.len()]
}

pub fn spinner_glyph(anim_ms: u64) -> &'static str {
    const FRAMES: [&str; 10] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
    FRAMES[((anim_ms / 85) as usize) % FRAMES.len()]
}

pub fn pulse_dot(anim_ms: u64) -> &'static str {
    const FRAMES: [&str; 6] = ["◉", "●", "●", "◉", "◎", "●"];
    FRAMES[((anim_ms / 240) as usize) % FRAMES.len()]
}
