use crate::{
    cosmos::{
        self, AMBER, BLUE, BORDER, CARD_ACTIVE_BG, CARD_BG, CORAL, DECK, DIM, INK, MINT,
        PULSAR_BLUE, RED, RULE, SILVER, TRACK, VIOLET, VOID, blend,
    },
    data::{Account, Dashboard, Limit, Provider, Reading, Time, monday},
};
use chrono::{Duration, Local};
use ratatui::{
    Frame,
    buffer::Buffer,
    layout::Rect,
    style::{Color, Modifier, Style},
    text::{Line, Span},
    widgets::Paragraph,
};
use std::borrow::Cow;
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

type Row = Line<'static>;
type Piece = Span<'static>;

pub(crate) struct DeckRow {
    line: Row,
    bg: Option<Color>,
}

impl DeckRow {
    fn space() -> Self {
        Self {
            line: Line::default(),
            bg: None,
        }
    }
    fn card(line: Row, bg: Color) -> Self {
        Self {
            line,
            bg: Some(bg),
        }
    }
    fn plain(line: Row) -> Self {
        Self { line, bg: None }
    }
}

#[derive(Copy, Clone, Default, PartialEq, Eq)]
pub enum Page {
    #[default]
    Usage,
    History,
    Insights,
    Agents,
    Resets,
    Help,
}

pub(crate) type DeckCacheKey = (u64, u8, usize, bool, bool, usize, usize, bool, i64);

#[derive(Default)]
pub struct View {
    pub page: Page,
    pub selected: usize,
    pub scroll: usize,
    pub left: bool,
    pub absolute: bool,
    pub demo: bool,
    pub live: bool,
    pub refreshing: bool,
    pub mono: bool,
    pub follow: bool,
    pub anim_ms: u64,
    pub paused: bool,
    pub history_weeks: usize,
    pub data_rev: u64,
    pub(crate) deck_cache_key: Option<DeckCacheKey>,
    pub(crate) deck_cache: (Vec<DeckRow>, usize, usize),
}
impl View {
    fn history_range(&self) -> usize {
        if self.history_weeks == 0 {
            8
        } else {
            self.history_weeks.clamp(1, 26)
        }
    }
}

fn tint(p: Provider) -> Color {
    match p {
        Provider::Claude => CORAL,
        Provider::Codex => MINT,
        Provider::Gemini => Color::Rgb(116, 175, 255),
        Provider::Amp => VIOLET,
        Provider::Grok => INK,
    }
}

fn text(s: impl Into<Cow<'static, str>>, c: Color) -> Piece {
    Span::styled(s.into(), Style::default().fg(c))
}

fn bold(s: impl Into<Cow<'static, str>>, c: Color) -> Piece {
    Span::styled(
        s.into(),
        Style::default().fg(c).add_modifier(Modifier::BOLD),
    )
}

fn pill(s: impl Into<Cow<'static, str>>, fg: Color, bg: Color, is_bold: bool) -> Piece {
    let mut style = Style::default().fg(fg).bg(bg);
    if is_bold {
        style = style.add_modifier(Modifier::BOLD);
    }
    Span::styled(s.into(), style)
}

fn space(n: usize) -> Piece {
    const SPACES: &str = "                                                                ";
    if n <= SPACES.len() {
        Span::raw(&SPACES[..n])
    } else {
        Span::raw(" ".repeat(n))
    }
}

fn fit(s: &str, n: usize) -> String {
    if s.width() <= n {
        return format!("{s}{}", " ".repeat(n - s.width()));
    }
    if n == 0 {
        return String::new();
    }
    let mut result = String::new();
    let mut width = 0;
    for ch in s.chars() {
        let next = width + ch.width().unwrap_or(0);
        if next >= n {
            break;
        }
        width = next;
        result.push(ch);
    }
    result.push('…');
    result.push_str(&" ".repeat(n - width - 1));
    result
}

fn ends(mut l: Vec<Piece>, r: Vec<Piece>, width: usize) -> Row {
    let n: usize = l.iter().chain(&r).map(Span::width).sum();
    if n <= width {
        l.push(space(width - n));
        l.extend(r);
    }
    Line::from(l)
}

pub fn duration(seconds: i64) -> String {
    let mins = (seconds.max(0) + 59) / 60;
    match mins {
        0 => "now".into(),
        1..60 => format!("{mins}m"),
        60..1440 => format!("{}h {:02}m", mins / 60, mins % 60),
        _ => format!("{}d {}h", mins / 1440, mins % 1440 / 60),
    }
}

fn age(r: &Reading, now: Time) -> String {
    let sec = (now - r.fetched_at).num_seconds();
    let ago = if sec < 60 {
        "just now".into()
    } else {
        format!("{} ago", duration(sec / 60 * 60))
    };
    format!(
        "{} · {ago}",
        if r.stale(now) {
            "Stale"
        } else if r.live {
            "Live"
        } else {
            "Saved"
        }
    )
}

fn until(t: Time, now: Time, absolute: bool) -> String {
    if absolute {
        t.with_timezone(&Local).format("%b %e %H:%M").to_string()
    } else if t <= now {
        "Due".into()
    } else {
        duration((t - now).num_seconds())
    }
}

fn when(w: &Limit, now: Time, absolute: bool) -> String {
    w.reset
        .map(|t| until(t, now, absolute))
        .or_else(|| w.reset_label.clone())
        .unwrap_or_else(|| "—".into())
}

fn percent(v: f64) -> String {
    if v > 0.0 && v < 1.0 {
        format!("{v:.1}%")
    } else {
        format!("{v:.0}%")
    }
}

fn meter(
    w: &Limit,
    left: bool,
    now: Time,
    color: Color,
    surface: Color,
    n: usize,
) -> Vec<Piece> {
    let mut pieces = Vec::with_capacity(n);
    let expected_pct = w.expected(now);
    let expected = expected_pct
        .map(|pct| ((if left { 100. - pct } else { pct }) / 100. * n as f64).floor() as usize);
    let over_pace = expected_pct.is_some_and(|exp| w.used >= exp + 10.0);
    let x = (w.percent(left) * n as f64 / 100.).clamp(0., n as f64);
    let filled_len = x.max(1.0);
    let dim_fill = blend(color, surface, 0.14);
    let bright_tip = blend(color, INK, 0.36);
    let track_tick = blend(TRACK, DIM, 0.42);

    for i in 0..n {
        let fill = x - i as f64;
        if expected == Some(i) {
            pieces.push(bold("│", if over_pace { AMBER } else { INK }));
        } else if fill >= 0.75 {
            let frac = (i as f64 / filled_len).clamp(0.0, 1.0);
            let c = if frac > 0.82 && x >= 3.0 {
                blend(color, bright_tip, (frac - 0.82) / 0.18)
            } else {
                blend(dim_fill, color, frac)
            };
            pieces.push(bold("━", c));
        } else if fill >= 0.25 || (i == 0 && x > 0.) {
            pieces.push(bold("╸", bright_tip));
        } else {
            // Calibrated subtle quartile tick tinting while keeping pure '─' glyphs.
            let is_quarter = n >= 16 && (i == n / 4 || i == n / 2 || i == (n * 3) / 4);
            pieces.push(text("─", if is_quarter { track_tick } else { TRACK }));
        }
    }
    pieces
}

fn details(r: &Reading, now: Time, absolute: bool) -> Vec<String> {
    let mut values = Vec::new();
    if let Some(n) = r.reset_count {
        let expired = r
            .resets
            .iter()
            .filter(|x| x.expires.is_some_and(|t| t <= now))
            .count() as u64;
        values.push(format!("Manual resets  {}", n.saturating_sub(expired)));
    }
    let mut active_idx = 0usize;
    for x in &r.resets {
        if let Some(t) = x.expires.filter(|t| *t > now) {
            active_idx += 1;
            values.push(format!(
                "{} {}  expires {}{}",
                x.name,
                active_idx,
                if absolute { "" } else { "in " },
                until(t, now, absolute)
            ))
        }
    }
    for c in &r.credits {
        values.push(format!("{}  {}", c.name, c.value));
        if let Some(d) = &c.detail {
            values.push(d.clone())
        }
    }
    values
}

fn widths(inner: usize, absolute: bool) -> (usize, usize, usize) {
    let reset = if absolute { 13 } else { 10 };
    let label = (inner / 3).clamp(16, 30);
    // inner = 2 (left pad) + label + 2 (gap) + bar + 7 (pct) + 2 (gap) + reset + 2 (right pad)
    (label, inner.saturating_sub(label + reset + 15).max(8), reset)
}

fn compact_widths(width: usize, absolute: bool) -> (usize, usize, usize) {
    let reset = if absolute { 12 } else { 9 };
    let label = (width / 3).clamp(15, 32);
    (label, width.saturating_sub(label + reset + 13), reset)
}

fn card_frame_top(width: usize, accent: Color, active: bool) -> DeckRow {
    let inner = width.saturating_sub(2);
    let edge = if active {
        blend(BORDER, accent, 0.58)
    } else {
        BORDER
    };
    let bar_len = if active { inner.min(10) } else { 0 };
    let rest = inner.saturating_sub(bar_len);
    let mut spans = vec![text("╭", if active { accent } else { edge })];
    if bar_len > 0 {
        spans.push(text("─".repeat(bar_len), blend(accent, edge, 0.35)));
    }
    if rest > 0 {
        spans.push(text("─".repeat(rest), edge));
    }
    spans.push(text("╮", edge));
    DeckRow::plain(Line::from(spans))
}

fn card_frame_bottom(width: usize, accent: Color, active: bool) -> DeckRow {
    let inner = width.saturating_sub(2);
    let edge = if active {
        blend(BORDER, accent, 0.48)
    } else {
        BORDER
    };
    DeckRow::plain(Line::from(vec![
        text("╰", if active { accent } else { edge }),
        text("─".repeat(inner), edge),
        text("╯", edge),
    ]))
}

fn wrap_card_row(content: Row, width: usize, accent: Color, active: bool, surface: Color) -> DeckRow {
    let inner = width.saturating_sub(2);
    let edge = if active {
        blend(BORDER, accent, 0.52)
    } else {
        BORDER
    };
    let left_glyph = if active { "┃" } else { "│" };
    let left_color = if active { accent } else { edge };

    let mut spans = Vec::with_capacity(content.spans.len() + 3);
    spans.push(text(left_glyph, left_color));
    let mut used = 0usize;
    for sp in content.spans {
        used += sp.width();
        spans.push(sp);
    }
    if used < inner {
        spans.push(space(inner - used));
    }
    spans.push(text("│", edge));
    DeckRow::card(Line::from(spans), surface)
}

fn card_blank(width: usize, accent: Color, active: bool, surface: Color) -> DeckRow {
    wrap_card_row(Line::default(), width, accent, active, surface)
}

fn card_divider(width: usize, accent: Color, active: bool, surface: Color) -> DeckRow {
    let inner = width.saturating_sub(2);
    let pad = 2usize;
    let rule_w = inner.saturating_sub(pad * 2);
    let rule_color = if active {
        blend(RULE, accent, 0.25)
    } else {
        RULE
    };
    let line = Line::from(vec![
        space(pad),
        text("─".repeat(rule_w), rule_color),
        space(pad),
    ]);
    wrap_card_row(line, width, accent, active, surface)
}

fn card_header(
    r: &Reading,
    inner: usize,
    active: bool,
    now: Time,
    surface: Color,
    mono: bool,
) -> Row {
    let c = tint(r.provider);
    let status = age(r, now);
    let (dot, dot_color, status_color) = if r.stale(now) {
        ("▲ ", AMBER, AMBER)
    } else if r.live {
        ("● ", MINT, SILVER)
    } else {
        ("○ ", DIM, DIM)
    };
    let right_w = dot.width() + status.width() + 2;
    let plan_w = r.plan.as_ref().map_or(0, |p| p.width() + 4);
    let max_title = inner.saturating_sub(right_w + plan_w + 6);
    let title = fit(&r.title(), r.title().width().min(max_title));

    let mut left = vec![
        space(2),
        bold(if active { "▸ " } else { "  " }, c),
        bold(if active { "◉ " } else { "● " }, c),
        bold(title, if active { blend(c, INK, 0.16) } else { c }),
    ];
    if let Some(plan) = &r.plan
        && inner > right_w + plan_w + 14
    {
        left.push(space(2));
        if mono {
            left.push(text(format!("[{plan}]"), DIM));
        } else {
            let badge_bg = blend(surface, c, 0.20);
            left.push(pill(format!(" {plan} "), blend(c, INK, 0.45), badge_bg, false));
        }
    }
    let right = vec![text(dot, dot_color), text(status, status_color), space(2)];
    ends(left, right, inner)
}

fn usage_card_rows(
    a: &Account,
    v: &View,
    now: Time,
    inner: usize,
    surface: Color,
) -> Vec<Row> {
    let r = &a.reading;
    let mut rows = Vec::new();
    let (label, bar_n, reset_w) = widths(inner, v.absolute);

    for (idx, w) in r.limits.iter().enumerate() {
        if idx > 0 {
            rows.push(Line::default());
        }
        let pct = percent(w.percent(v.left));
        let color = if w.used >= 90. {
            RED
        } else if w.used >= 75. {
            AMBER
        } else {
            tint(r.provider)
        };
        let at = when(w, now, v.absolute);
        let due = w.reset.is_some_and(|t| t <= now);
        let time_color = if due { AMBER } else { DIM };
        let time_prefix = if at == "—" {
            ""
        } else if due {
            "! "
        } else {
            "◷ "
        };
        let time_text = format!("{time_prefix}{at}");

        if inner < 66 {
            rows.push(ends(
                vec![
                    space(2),
                    text(fit(&w.name, inner.saturating_sub(12)), INK),
                ],
                vec![bold(pct, color), space(2)],
                inner,
            ));
            let mut bar_line = vec![space(2)];
            bar_line.extend(meter(
                w,
                v.left,
                now,
                color,
                surface,
                inner.saturating_sub(reset_w + 6).max(6),
            ));
            rows.push(ends(
                bar_line,
                vec![
                    text(fit(&time_text, reset_w).trim_end().to_string(), time_color),
                    space(2),
                ],
                inner,
            ));
        } else {
            let mut line = vec![space(2), text(fit(&w.name, label), INK), space(2)];
            line.extend(meter(w, v.left, now, color, surface, bar_n));
            line.push(bold(format!(" {pct:>6}"), color));
            rows.push(ends(
                line,
                vec![
                    text(fit(&time_text, reset_w).trim_end().to_string(), time_color),
                    space(2),
                ],
                inner,
            ));
        }
    }

    let detail_items = details(r, now, v.absolute);
    if !detail_items.is_empty() {
        if !rows.is_empty() {
            rows.push(Line::default());
        }
        let usable = inner.saturating_sub(2);
        let mut line = Vec::new();
        let mut len = 2usize;
        let mut detail_rows = Vec::new();
        for item in detail_items {
            if len + item.width() + 5 > usable && !line.is_empty() {
                detail_rows.push(Row::from(line));
                line = Vec::new();
                len = 2;
            }
            if line.is_empty() {
                line.push(space(2));
            } else {
                line.push(text("  ·  ", DIM));
                len += 5;
            }
            let (key, val) = item.split_once("  ").unwrap_or((&item, ""));
            let available = usable.saturating_sub(len);
            let key_width = if val.is_empty() {
                available
            } else {
                available.saturating_sub(val.width() + 2).max(6)
            };
            let key_fit = fit(key, key.width().min(key_width));
            len += key_fit.width();
            line.push(text(key_fit, DIM));
            if !val.is_empty() {
                let value = fit(val, val.width().min(usable.saturating_sub(len + 2)));
                len += value.width() + 2;
                let val_color = if value.contains("On") {
                    MINT
                } else if value.starts_with("expires") {
                    BLUE
                } else {
                    INK
                };
                line.push(bold(format!("  {value}"), val_color));
            }
        }
        if !line.is_empty() {
            detail_rows.push(Row::from(line));
        }
        for (i, drow) in detail_rows.into_iter().enumerate() {
            if i > 0 {
                rows.push(Line::default());
            }
            rows.push(drow);
        }
    }

    rows
}

fn sparkline(values: &[Option<f64>], max_val: f64, accent: Color) -> Vec<Piece> {
    const BARS: [&str; 7] = ["▁", "▂", "▃", "▄", "▅", "▆", "▇"];
    let ceiling = max_val.max(1.0);
    values
        .iter()
        .enumerate()
        .map(|(i, v)| match v {
            Some(x) => {
                let ratio = (*x / ceiling).clamp(0.0, 1.0);
                let idx = ((ratio * (BARS.len() - 1) as f64).round() as usize).min(BARS.len() - 1);
                let c = if i + 1 == values.len() {
                    accent
                } else if *x >= 90.0 && max_val <= 100.0 {
                    RED
                } else if *x >= 75.0 && max_val <= 100.0 {
                    AMBER
                } else {
                    blend(DIM, accent, 0.35 + ratio * 0.45)
                };
                text(BARS[idx], c)
            }
            None => text("·", TRACK),
        })
        .collect()
}

fn heatmap_glyph(ratio: f64) -> &'static str {
    if ratio >= 0.85 {
        "█"
    } else if ratio >= 0.60 {
        "▓"
    } else if ratio >= 0.30 {
        "▒"
    } else {
        "░"
    }
}

fn history_heatmap_card(
    board: &Dashboard,
    range: usize,
    now: Time,
    width: usize,
    mono: bool,
) -> Vec<DeckRow> {
    if board.accounts.is_empty() || width < 52 {
        return Vec::new();
    }
    let inner = width.saturating_sub(2);
    let weeks: Vec<_> = (0..range)
        .rev()
        .map(|i| monday(now) - Duration::weeks(i as i64))
        .collect();
    let mut deck = Vec::new();
    deck.push(card_frame_top(width, PULSAR_BLUE, false));
    let header_left = vec![
        space(2),
        bold(format!("◷  {range}-WEEK PEAK INTENSITY"), PULSAR_BLUE),
    ];
    let header_right = if mono {
        vec![text("26W LOCAL JSON  ", DIM)]
    } else {
        vec![
            pill(" 26W LOCAL JSON ", MINT, blend(CARD_BG, MINT, 0.16), false),
            space(2),
        ]
    };
    deck.push(wrap_card_row(
        ends(header_left, header_right, inner),
        width,
        PULSAR_BLUE,
        false,
        CARD_BG,
    ));
    deck.push(card_divider(width, PULSAR_BLUE, false, CARD_BG));

    let cell_w = if range <= 12 && inner >= 72 { 2 } else { 1 };
    let grid_w = range * cell_w;
    let peak_col = 9usize;
    let label_w = inner
        .saturating_sub(grid_w + peak_col + 8)
        .clamp(10, 22);

    for a in &board.accounts {
        let accent = tint(a.reading.provider);
        let title = a.reading.title();
        let is_amp = a.reading.provider == Provider::Amp;
        let primary_win = if is_amp {
            None
        } else {
            let mut names: Vec<String> = a
                .weeks
                .values()
                .flat_map(|w| w.peaks.keys().cloned())
                .collect();
            names.sort();
            names.dedup();
            names
                .iter()
                .find(|n| n.to_ascii_lowercase().contains("weekly"))
                .cloned()
                .or_else(|| names.into_iter().next())
        };
        let max_cost = if is_amp {
            weeks
                .iter()
                .filter_map(|d| a.weeks.get(d).and_then(|w| w.cost))
                .fold(1.0_f64, f64::max)
        } else {
            100.0
        };
        let mut pieces = vec![space(2), bold(fit(&title, label_w), accent), space(2)];
        let mut best: Option<f64> = None;
        for (i, d) in weeks.iter().enumerate() {
            let val = if is_amp {
                a.weeks.get(d).and_then(|w| w.cost)
            } else {
                primary_win
                    .as_ref()
                    .and_then(|win| a.weeks.get(d).and_then(|w| w.peaks.get(win)).copied())
            };
            if let Some(v) = val {
                best = Some(best.map_or(v, |b| b.max(v)));
                let ratio = (v / max_cost).clamp(0.05, 1.0);
                let g = heatmap_glyph(ratio);
                let col = if i + 1 == weeks.len() {
                    accent
                } else if !is_amp && v >= 90.0 {
                    RED
                } else if !is_amp && v >= 75.0 {
                    AMBER
                } else {
                    blend(DIM, accent, 0.25 + ratio * 0.75)
                };
                if cell_w == 2 {
                    pieces.push(text(format!("{g} "), col));
                } else {
                    pieces.push(text(g, col));
                }
            } else if cell_w == 2 {
                pieces.push(text("· ", TRACK));
            } else {
                pieces.push(text("·", TRACK));
            }
        }
        let peak_str = match best {
            Some(v) if is_amp => format!("{}{v:.2}", '$'),
            Some(v) => percent(v),
            None => "—".into(),
        };
        let right = vec![bold(format!("{peak_str:>peak_col$}"), if best.is_some() { INK } else { DIM }), space(2)];
        deck.push(wrap_card_row(
            ends(pieces, right, inner),
            width,
            PULSAR_BLUE,
            false,
            CARD_BG,
        ));
    }

    let first_lbl = weeks
        .first()
        .map(|d| d.format("%b %e").to_string())
        .unwrap_or_default();
    let axis_pad = label_w + 4;
    let axis_span = grid_w;
    let mut axis = vec![space(axis_pad), text(first_lbl.clone(), DIM)];
    let fill = axis_span.saturating_sub(first_lbl.width() + 3);
    if fill > 0 {
        axis.push(space(fill));
        axis.push(text("NOW", BLUE));
    }
    deck.push(wrap_card_row(
        Line::from(axis),
        width,
        PULSAR_BLUE,
        false,
        CARD_BG,
    ));
    deck.push(card_frame_bottom(width, PULSAR_BLUE, false));
    deck.push(DeckRow::space());
    deck
}

fn history_card_rows(a: &Account, now: Time, inner: usize, spaced: bool, range: usize) -> Vec<Row> {
    let spark_len = range.min(14);
    let show_spark = inner >= 86;
    let spark_reserve = if show_spark { spark_len + 3 } else { 0 };
    let count = ((inner.saturating_sub(24 + spark_reserve)) / 8).clamp(2, range.min(10));
    let name_width = inner.saturating_sub(count * 8 + spark_reserve + 4).max(10);
    let weeks: Vec<_> = (0..count)
        .rev()
        .map(|i| monday(now) - Duration::weeks(i as i64))
        .collect();
    let range_weeks: Vec<_> = (0..range)
        .rev()
        .map(|i| monday(now) - Duration::weeks(i as i64))
        .collect();
    let spark_weeks: Vec<_> = (0..spark_len)
        .rev()
        .map(|i| monday(now) - Duration::weeks(i as i64))
        .collect();
    let mut names = std::collections::BTreeSet::new();
    let mut cost = false;
    let mut tokens = false;
    let mut orb = false;
    for d in &range_weeks {
        if let Some(w) = a.weeks.get(d) {
            names.extend(w.peaks.keys());
            cost |= w.cost.is_some();
            tokens |= w.tokens.is_some();
            orb |= w.orb_hours.is_some();
        }
    }

    let accent = tint(a.reading.provider);
    let mut lines = Vec::new();

    // Week-of header row
    {
        let mut pieces = vec![space(2), text(fit("Week of", name_width), DIM)];
        if show_spark {
            pieces.push(text(format!("  {:<spark_len$} ", "TREND"), DIM));
        }
        for (i, d) in weeks.iter().enumerate() {
            let s = d.format("%b %e").to_string();
            let formatted = format!("{:>8}", fit(&s, 8).trim_end());
            if i == count - 1 {
                pieces.push(bold(formatted, accent));
            } else {
                pieces.push(text(formatted, DIM));
            }
        }
        lines.push(Line::from(pieces));
    }

    let push_metric = |lines: &mut Vec<Row>,
                       name: &str,
                       values: Vec<(String, Option<f64>)>,
                       spark_vals: Vec<Option<f64>>,
                       heat_pct: bool,
                       max_for_spark: f64| {
        if spaced {
            lines.push(Line::default());
        }
        let mut pieces = vec![space(2), text(fit(name, name_width), SILVER)];
        if show_spark {
            pieces.push(space(2));
            pieces.extend(sparkline(&spark_vals, max_for_spark, accent));
            pieces.push(space(1));
        }
        for (i, (s, raw)) in values.iter().enumerate() {
            let formatted = format!("{:>8}", fit(s, 8).trim_end());
            if s == "—" {
                pieces.push(text(formatted, TRACK));
            } else if i == count - 1 {
                pieces.push(bold(formatted, accent));
            } else if heat_pct && raw.is_some_and(|v| v >= 90.0) {
                pieces.push(text(formatted, RED));
            } else if heat_pct && raw.is_some_and(|v| v >= 75.0) {
                pieces.push(text(formatted, AMBER));
            } else {
                pieces.push(text(formatted, INK));
            }
        }
        lines.push(Line::from(pieces));
    };

    let mut summary_parts: Vec<String> = Vec::new();
    let mut primary_name: Option<String> = None;
    for name in &names {
        if primary_name.is_none() || name.to_ascii_lowercase().contains("weekly") {
            primary_name = Some((*name).clone());
            if name.to_ascii_lowercase().contains("weekly") {
                break;
            }
        }
    }

    for name in names {
        let vals: Vec<_> = weeks
            .iter()
            .map(|d| {
                a.weeks
                    .get(d)
                    .and_then(|w| w.peaks.get(name))
                    .map(|pct| (percent(*pct), Some(*pct)))
                    .unwrap_or_else(|| ("—".into(), None))
            })
            .collect();
        let sparks: Vec<Option<f64>> = spark_weeks
            .iter()
            .map(|d| a.weeks.get(d).and_then(|w| w.peaks.get(name)).copied())
            .collect();
        push_metric(&mut lines, name, vals, sparks, true, 100.0);
    }

    if let Some(ref primary) = primary_name {
        let range_vals: Vec<f64> = range_weeks
            .iter()
            .filter_map(|d| a.weeks.get(d).and_then(|w| w.peaks.get(primary)).copied())
            .collect();
        if !range_vals.is_empty() {
            let peak_v = range_vals.iter().copied().fold(0.0_f64, f64::max);
            let avg_v = range_vals.iter().sum::<f64>() / range_vals.len() as f64;
            let pressure = range_vals.iter().filter(|v| **v >= 90.0).count();
            summary_parts.push(format!("{range}W peak {}", percent(peak_v)));
            summary_parts.push(format!("avg {}", percent(avg_v)));
            if range_weeks.len() >= 3 {
                let last_full = a
                    .weeks
                    .get(&range_weeks[range_weeks.len() - 2])
                    .and_then(|w| w.peaks.get(primary))
                    .copied();
                let prev_full = a
                    .weeks
                    .get(&range_weeks[range_weeks.len() - 3])
                    .and_then(|w| w.peaks.get(primary))
                    .copied();
                if let (Some(l), Some(p)) = (last_full, prev_full) {
                    let d = (l - p).round() as i64;
                    summary_parts.push(format!("WoW {}{} pts", if d >= 0 { "+" } else { "−" }, d.abs()));
                }
            }
            if pressure > 0 {
                summary_parts.push(format!("≥90%: {pressure}w"));
            }
        }
    }

    if cost {
        let vals: Vec<_> = weeks
            .iter()
            .map(|d| {
                a.weeks
                    .get(d)
                    .and_then(|w| w.cost)
                    .map(|v| (format!("{}{:0.2}", '$', v), Some(v)))
                    .unwrap_or_else(|| ("—".into(), None))
            })
            .collect();
        let sparks: Vec<Option<f64>> = spark_weeks
            .iter()
            .map(|d| a.weeks.get(d).and_then(|w| w.cost))
            .collect();
        let all_costs: Vec<f64> = range_weeks
            .iter()
            .filter_map(|d| a.weeks.get(d).and_then(|w| w.cost))
            .collect();
        let max_c = all_costs.iter().copied().fold(1.0_f64, f64::max);
        push_metric(&mut lines, "Cost · USD", vals, sparks, false, max_c);
        if !all_costs.is_empty() {
            let total: f64 = all_costs.iter().sum();
            let avg = total / all_costs.len() as f64;
            summary_parts.push(format!("{range}W total ${total:.2}"));
            summary_parts.push(format!("avg ${avg:.2}/wk"));
            if range_weeks.len() >= 3 {
                let l = a.weeks.get(&range_weeks[range_weeks.len() - 2]).and_then(|w| w.cost);
                let p = a.weeks.get(&range_weeks[range_weeks.len() - 3]).and_then(|w| w.cost);
                if let (Some(lv), Some(pv)) = (l, p) {
                    let diff = lv - pv;
                    summary_parts.push(format!(
                        "WoW {}${:.2}",
                        if diff >= 0.0 { "+" } else { "−" },
                        diff.abs()
                    ));
                }
            }
        }
    }

    if tokens {
        let fmt_tok = |v: u64| {
            if v >= 1_000_000 {
                format!("{:.1}M", v as f64 / 1e6)
            } else if v >= 10000 {
                format!("{}k", v / 1000)
            } else {
                v.to_string()
            }
        };
        let vals: Vec<_> = weeks
            .iter()
            .map(|d| {
                a.weeks
                    .get(d)
                    .and_then(|w| w.tokens)
                    .map(|v| (fmt_tok(v), Some(v as f64)))
                    .unwrap_or_else(|| ("—".into(), None))
            })
            .collect();
        let sparks: Vec<Option<f64>> = spark_weeks
            .iter()
            .map(|d| a.weeks.get(d).and_then(|w| w.tokens).map(|v| v as f64))
            .collect();
        let max_t = sparks
            .iter()
            .flatten()
            .copied()
            .fold(1.0_f64, f64::max);
        push_metric(&mut lines, "Tokens", vals, sparks, false, max_t);
    }

    if orb {
        let vals: Vec<_> = weeks
            .iter()
            .map(|d| {
                a.weeks
                    .get(d)
                    .and_then(|w| w.orb_hours)
                    .map(|v| (format!("{v:.1}h"), Some(v)))
                    .unwrap_or_else(|| ("—".into(), None))
            })
            .collect();
        let sparks: Vec<Option<f64>> = spark_weeks
            .iter()
            .map(|d| a.weeks.get(d).and_then(|w| w.orb_hours))
            .collect();
        let total_orb: f64 = range_weeks
            .iter()
            .filter_map(|d| a.weeks.get(d).and_then(|w| w.orb_hours))
            .sum();
        let max_o = sparks.iter().flatten().copied().fold(1.0_f64, f64::max);
        push_metric(&mut lines, "Orb hrs", vals, sparks, false, max_o);
        if total_orb > 0.0 {
            summary_parts.push(format!("{total_orb:.1}h Orb"));
        }
    }

    if !summary_parts.is_empty() {
        if spaced {
            lines.push(Line::default());
        }
        let line = summary_parts.join("  ·  ");
        lines.push(Line::from(vec![
            space(2),
            text(fit(&line, inner.saturating_sub(4)), DIM),
        ]));
    }

    if lines.len() == 1 {
        if spaced {
            lines.push(Line::default());
        }
        lines.push(Line::from(vec![
            space(2),
            text("No weekly readings yet.", DIM),
        ]));
    }
    lines
}

struct InsightItem {
    badge: &'static str,
    message: String,
    color: Color,
    alert: bool,
}

fn insights(r: &Reading, now: Time) -> Vec<InsightItem> {
    let mut items = Vec::new();
    if r.stale(now) {
        items.push(InsightItem {
            badge: "▲ STALE",
            message: "Saved data is over an hour old. Refresh before relying on pace.".into(),
            color: AMBER,
            alert: true,
        });
        return items;
    }
    for w in &r.limits {
        if let Some(note) = w.pace(now) {
            let ahead = w.used >= w.expected(now).unwrap_or(100.);
            let full = w.used >= 100.0;
            items.push(InsightItem {
                badge: if full {
                    "▲ FULL "
                } else if ahead {
                    "▲ AHEAD"
                } else {
                    "▼ PACE "
                },
                message: format!("{}  ·  {note}", w.name),
                color: if full {
                    RED
                } else if ahead {
                    AMBER
                } else {
                    BLUE
                },
                alert: ahead || full,
            });
        } else if w.reset.is_some_and(|t| t <= now) {
            items.push(InsightItem {
                badge: " ▲ DUE ",
                message: format!("{}  ·  Reset due, refresh usage", w.name),
                color: AMBER,
                alert: true,
            });
        }
    }
    let mut active_idx = 0usize;
    for reset in &r.resets {
        if let Some(t) = reset.expires.filter(|t| *t > now) {
            active_idx += 1;
            if t <= now + Duration::days(7) {
                items.push(InsightItem {
                    badge: "◷ RESET",
                    message: format!(
                        "{} {}  ·  expires in {}",
                        reset.name,
                        active_idx,
                        duration((t - now).num_seconds())
                    ),
                    color: VIOLET,
                    alert: false,
                });
            }
        }
    }
    if items.is_empty() {
        let msg = if r.limits.is_empty() {
            "Credits are balances. See History for recorded costs."
        } else if !r.limits.iter().any(|w| w.expected(now).is_some()) {
            "Waiting for a known reset window."
        } else {
            "No pace or reset alerts."
        };
        items.push(InsightItem {
            badge: " ✦ OK  ",
            message: msg.into(),
            color: DIM,
            alert: false,
        });
    }
    items
}

fn wrapped_pieces(prefix: Vec<Piece>, message: &str, color: Color, width: usize) -> Vec<Row> {
    let indent: usize = prefix.iter().map(Span::width).sum();
    let available = width.saturating_sub(indent + 2).max(8);
    let mut result = Vec::new();
    let mut line = String::new();
    for word in message.split_whitespace() {
        if !line.is_empty() && line.width() + word.width() + 1 > available {
            result.push(std::mem::take(&mut line));
        }
        if !line.is_empty() {
            line.push(' ');
        }
        if word.width() <= available {
            line.push_str(word);
        } else {
            line.push_str(&fit(word, available));
        }
    }
    result.push(line);
    result
        .into_iter()
        .enumerate()
        .map(|(i, line)| {
            let mut spans = if i == 0 {
                prefix.clone()
            } else {
                vec![space(indent)]
            };
            spans.push(text(line, color));
            Line::from(spans)
        })
        .collect()
}

fn help_cards(width: usize, mono: bool) -> Vec<DeckRow> {
    let inner = width.saturating_sub(2);
    let mut deck = Vec::new();
    let keycap_bg = blend(CARD_BG, PULSAR_BLUE, 0.22);

    let shortcuts = [
        ("↑ ↓ / j k", "Select an account card"),
        ("1–5 / Tab", "Switch Usage, History, Insights, Agents, Resets"),
        ("Page Up / Down", "Scroll longer provider lists"),
        ("u", "Toggle used and remaining percentages"),
        ("d", "Toggle relative and local reset dates"),
        ("w", "Cycle history range (8W / 12W / 26W)"),
        ("r", "Refresh the current data source"),
        ("a", "Pause or resume cosmic starfield motion"),
        ("? / Esc", "Open or close keyboard help"),
        ("q / Ctrl+C", "Quit and restore the terminal"),
    ];
    let guide = [
        ("│  Pace marker", "Expected usage at this point in the reset window"),
        ("History", "Peak observed usage per week, starting Monday"),
        ("Insights", "10 points ahead, or 15 behind after 20% elapsed"),
        ("Sources", "Saved history by default. --live queries installed CLIs."),
    ];

    // Card 1: Shortcuts
    deck.push(card_frame_top(width, BLUE, true));
    deck.push(wrap_card_row(
        Line::from(vec![
            space(2),
            bold("✦  KEYBOARD SHORTCUTS", BLUE),
        ]),
        width,
        BLUE,
        true,
        CARD_ACTIVE_BG,
    ));
    deck.push(card_divider(width, BLUE, true, CARD_ACTIVE_BG));
    for (idx, (key, desc)) in shortcuts.iter().enumerate() {
        if idx > 0 {
            deck.push(card_blank(width, BLUE, true, CARD_ACTIVE_BG));
        }
        let prefix = if mono {
            vec![space(2), bold(format!("{key:<18}"), BLUE)]
        } else {
            let pad = 17usize.saturating_sub(key.width());
            vec![
                space(2),
                pill(format!(" {key} "), BLUE, keycap_bg, true),
                space(pad + 2),
            ]
        };
        for r in wrapped_pieces(prefix, desc, SILVER, inner) {
            deck.push(wrap_card_row(r, width, BLUE, true, CARD_ACTIVE_BG));
        }
    }
    deck.push(card_frame_bottom(width, BLUE, true));
    deck.push(DeckRow::space());

    // Card 2: Telemetry Guide
    deck.push(card_frame_top(width, VIOLET, false));
    deck.push(wrap_card_row(
        Line::from(vec![
            space(2),
            bold("◈  TELEMETRY GUIDE", VIOLET),
        ]),
        width,
        VIOLET,
        false,
        CARD_BG,
    ));
    deck.push(card_divider(width, VIOLET, false, CARD_BG));
    for (idx, (key, desc)) in guide.iter().enumerate() {
        if idx > 0 {
            deck.push(card_blank(width, VIOLET, false, CARD_BG));
        }
        let prefix = vec![space(2), bold(format!("{key:<18}"), BLUE), space(2)];
        for r in wrapped_pieces(prefix, desc, DIM, inner) {
            deck.push(wrap_card_row(r, width, VIOLET, false, CARD_BG));
        }
    }
    deck.push(card_frame_bottom(width, VIOLET, false));
    deck
}

fn heading(v: &View, width: usize, framed: bool) -> Row {
    let mode = if v.left { "LEFT" } else { "USED" };
    let inner = if framed { width.saturating_sub(2) } else { width };
    let pad = if framed { 3 } else { 2 };
    match v.page {
        Page::Usage if inner >= 66 => {
            let (label, bar_n, _) = if framed {
                widths(inner, v.absolute)
            } else {
                compact_widths(width, v.absolute)
            };
            ends(
                vec![
                    space(pad),
                    text(format!("{:label$}  {:bar_n$}", "PROVIDER / LIMIT", ""), DIM),
                    bold(format!(" {mode:>6}"), BLUE),
                ],
                vec![text("RESETS", DIM), space(pad)],
                width,
            )
        }
        Page::Usage => ends(
            vec![space(pad), text("PROVIDER / LIMIT", DIM)],
            vec![bold(mode, BLUE), space(pad)],
            width,
        ),
        Page::History => {
            let range = v.history_range();
            Line::from(vec![
                space(pad),
                text(
                    if width < 64 {
                        format!("WEEKLY PEAKS · {range}W · w: range")
                    } else {
                        format!("WEEKLY PEAKS  ·  {range}W  ·  Monday start  ·  Press w for 8W / 12W / 26W")
                    },
                    DIM,
                ),
            ])
        }
        Page::Insights => Line::from(vec![
            space(pad),
            text("PACE  /  EXPIRING RESETS", DIM),
        ]),
        Page::Agents => Line::from(vec![
            space(pad),
            text("LOCAL CODING AGENTS  ·  CLAUDE CODE · CODEX · GEMINI CLI · OPENCODE (7D)", DIM),
        ]),
        Page::Resets => Line::from(vec![
            space(pad),
            text("UPCOMING RESETS & VOUCHERS  ·  CHRONOLOGICAL  ·  PRESS d FOR LOCAL DATES", DIM),
        ]),
        Page::Help => Line::from(vec![
            space(pad),
            text("KEYBOARD SHORTCUTS  ·  PRESS ESC TO RETURN", DIM),
        ]),
    }
}

fn agents_cards(board: &Dashboard, width: usize, mono: bool) -> Vec<DeckRow> {
    let inner = width.saturating_sub(2);
    let mut rows = Vec::new();
    let Some(ref agents) = board.local_agents else {
        rows.push(card_frame_top(width, VIOLET, true));
        rows.push(wrap_card_row(
            Line::from(vec![space(2), bold("✦  LOCAL CODING AGENTS (7D)", VIOLET)]),
            width,
            VIOLET,
            true,
            CARD_ACTIVE_BG,
        ));
        rows.push(card_divider(width, VIOLET, true, CARD_ACTIVE_BG));
        let msg = "No local Claude Code, Codex CLI, Gemini CLI, or OpenCode sessions found in the last 7 days. Try `pulsarbar --agents daily --days 30` for a 30-day breakdown.";
        for line in wrapped_pieces(vec![space(2)], msg, DIM, inner) {
            rows.push(wrap_card_row(line, width, VIOLET, true, CARD_ACTIVE_BG));
        }
        rows.push(card_frame_bottom(width, VIOLET, true));
        return rows;
    };
    if !agents.has_activity() {
        rows.push(card_frame_top(width, VIOLET, true));
        rows.push(wrap_card_row(
            Line::from(vec![space(2), bold("✦  LOCAL CODING AGENTS (7D)", VIOLET)]),
            width,
            VIOLET,
            true,
            CARD_ACTIVE_BG,
        ));
        rows.push(card_divider(width, VIOLET, true, CARD_ACTIVE_BG));
        for line in wrapped_pieces(
            vec![space(2)],
            "Zero local agent tokens recorded in the trailing 7 days.",
            DIM,
            inner,
        ) {
            rows.push(wrap_card_row(line, width, VIOLET, true, CARD_ACTIVE_BG));
        }
        rows.push(card_frame_bottom(width, VIOLET, true));
        return rows;
    }

    // Card 1: Combined summary + per-agent breakdown
    rows.push(card_frame_top(width, VIOLET, true));
    let cache = agents
        .cache_hit_percent_7d()
        .map(|c| format!("  ·  {}% cache", c.round() as u64))
        .unwrap_or_default();
    rows.push(wrap_card_row(
        ends(
            vec![space(2), bold("✦  LOCAL CODING AGENTS · 7D", VIOLET)],
            vec![
                bold(format!("~${:.2} API eq.", agents.estimated_api_usd_7d()), MINT),
                space(2),
            ],
            inner,
        ),
        width,
        VIOLET,
        true,
        CARD_ACTIVE_BG,
    ));
    rows.push(card_divider(width, VIOLET, true, CARD_ACTIVE_BG));
    let headline = format!(
        "24h: {} sessions, {} tokens   ·   7d: {} sessions, {} tokens{cache}",
        agents.sessions_24h(),
        fmt_tokens(agents.tokens_24h()),
        agents.sessions_7d(),
        fmt_tokens(agents.tokens_7d()),
    );
    for line in wrapped_pieces(vec![space(2)], &headline, INK, inner) {
        rows.push(wrap_card_row(line, width, VIOLET, true, CARD_ACTIVE_BG));
    }

    type AgentRow<'a> = (&'a str, Color, Option<(usize, u64, f64)>);
    let breakdown: [AgentRow<'_>; 4] = [
        (
            "Claude Code",
            CORAL,
            agents.claude_code.as_ref().filter(|c| c.has_activity()).map(|c| {
                (c.last_7d.sessions, c.last_7d.total_tokens(), c.last_7d.estimated_api_usd)
            }),
        ),
        (
            "Codex CLI",
            MINT,
            agents.codex.as_ref().filter(|c| c.has_activity()).map(|c| {
                (c.last_7d.sessions, c.last_7d.total_tokens(), c.last_7d.estimated_api_usd)
            }),
        ),
        (
            "Gemini CLI",
            Color::Rgb(116, 175, 255),
            agents.gemini_cli.as_ref().filter(|c| c.has_activity()).map(|c| {
                (c.last_7d.sessions, c.last_7d.total_tokens(), c.last_7d.estimated_api_usd)
            }),
        ),
        (
            "OpenCode",
            AMBER,
            agents.opencode.as_ref().filter(|c| c.has_activity()).map(|c| {
                (c.last_7d.sessions, c.last_7d.total_tokens(), c.last_7d.estimated_api_usd)
            }),
        ),
    ];
    let total_tok = agents.tokens_7d().max(1);
    let bar_w = inner.saturating_sub(48).clamp(8, 28);
    for (name, col, stats) in breakdown {
        let Some((sess, tok, usd)) = stats else {
            continue;
        };
        let filled = ((tok as f64 / total_tok as f64) * bar_w as f64).round() as usize;
        let filled = filled.clamp(1, bar_w);
        let bar = format!("{}{}", "█".repeat(filled), "░".repeat(bar_w - filled));
        let line = ends(
            vec![
                space(2),
                bold(fit(name, 14), col),
                space(1),
                text(bar, if mono { INK } else { col }),
                space(2),
                text(format!("{:>8}", fmt_tokens(tok)), INK),
            ],
            vec![
                text(format!("{sess} sess  ·  ~${usd:.2}"), DIM),
                space(2),
            ],
            inner,
        );
        rows.push(wrap_card_row(line, width, VIOLET, true, CARD_ACTIVE_BG));
    }
    rows.push(card_frame_bottom(width, VIOLET, true));

    // Card 2: Top Repositories (7d)
    if !agents.top_repos_7d.is_empty() {
        rows.push(DeckRow::space());
        rows.push(card_frame_top(width, BLUE, false));
        rows.push(wrap_card_row(
            Line::from(vec![space(2), bold("◈  TOP REPOSITORIES (7D)", BLUE)]),
            width,
            BLUE,
            false,
            CARD_BG,
        ));
        rows.push(card_divider(width, BLUE, false, CARD_BG));
        let max_repo = agents
            .top_repos_7d
            .iter()
            .map(|r| r.total_tokens())
            .max()
            .unwrap_or(1)
            .max(1);
        let rbar_w = inner.saturating_sub(50).clamp(8, 26);
        for repo in agents.top_repos_7d.iter().take(8) {
            let tok = repo.total_tokens();
            let filled = ((tok as f64 / max_repo as f64) * rbar_w as f64).round() as usize;
            let filled = filled.clamp(1, rbar_w);
            let bar = format!("{}{}", "▓".repeat(filled), "░".repeat(rbar_w - filled));
            let line = ends(
                vec![
                    space(2),
                    text(fit(&repo.name, 20), INK),
                    space(1),
                    text(bar, if mono { INK } else { BLUE }),
                    space(2),
                    bold(format!("{:>8}", fmt_tokens(tok)), SILVER),
                ],
                vec![
                    text(
                        format!("{} sess  ·  ~${:.2}", repo.sessions, repo.estimated_api_usd),
                        DIM,
                    ),
                    space(2),
                ],
                inner,
            );
            rows.push(wrap_card_row(line, width, BLUE, false, CARD_BG));
        }
        rows.push(card_frame_bottom(width, BLUE, false));
    }
    rows
}

fn resets_cards(board: &Dashboard, v: &View, now: Time, width: usize) -> Vec<DeckRow> {
    let inner = width.saturating_sub(2);
    let items = collect_upcoming_resets(board, now);
    let mut rows = Vec::new();
    rows.push(card_frame_top(width, BLUE, true));
    rows.push(wrap_card_row(
        ends(
            vec![space(2), bold("◷  UPCOMING RESETS & VOUCHERS", BLUE)],
            vec![
                text(
                    format!("{} scheduled", items.len()),
                    DIM,
                ),
                space(2),
            ],
            inner,
        ),
        width,
        BLUE,
        true,
        CARD_ACTIVE_BG,
    ));
    rows.push(card_divider(width, BLUE, true, CARD_ACTIVE_BG));
    if items.is_empty() {
        for line in wrapped_pieces(
            vec![space(2)],
            "No upcoming quota resets or expiring vouchers found.",
            DIM,
            inner,
        ) {
            rows.push(wrap_card_row(line, width, BLUE, true, CARD_ACTIVE_BG));
        }
        rows.push(card_frame_bottom(width, BLUE, true));
        return rows;
    }

    let title_w = inner.saturating_sub(44).clamp(14, 48);
    for (idx, e) in items.iter().take(24).enumerate() {
        if idx > 0 && idx % 6 == 0 {
            rows.push(card_blank(width, BLUE, true, CARD_ACTIVE_BG));
        }
        let (badge_txt, badge_col) = match e.kind {
            "sessionReset" => (" 5H RESET ", BLUE),
            "manualResetExpiry" => (" VOUCHER  ", VIOLET),
            _ => ("  WEEKLY  ", CORAL),
        };
        let badge_span = if v.mono {
            bold(format!("{:<10}", badge_txt.trim()), badge_col)
        } else {
            pill(
                badge_txt,
                badge_col,
                blend(CARD_ACTIVE_BG, badge_col, 0.22),
                true,
            )
        };
        let when_str = until(e.at, now, v.absolute);
        let line = ends(
            vec![
                space(2),
                badge_span,
                space(2),
                bold(fit(&when_str, 12), INK),
                space(1),
                text(fit(&e.title, title_w), SILVER),
            ],
            vec![text(e.detail.clone(), DIM), space(2)],
            inner,
        );
        rows.push(wrap_card_row(line, width, BLUE, true, CARD_ACTIVE_BG));
    }
    rows.push(card_frame_bottom(width, BLUE, true));
    rows
}

fn deck_content(
    board: &Dashboard,
    v: &View,
    now: Time,
    width: usize,
) -> (Vec<DeckRow>, usize, usize) {
    if v.page == Page::Help {
        return (help_cards(width, v.mono), 0, 0);
    }
    if v.page == Page::Agents {
        return (agents_cards(board, width, v.mono), 0, 0);
    }
    if v.page == Page::Resets {
        return (resets_cards(board, v, now, width), 0, 0);
    }

    let inner = width.saturating_sub(2);
    let mut rows = Vec::new();
    let mut selected = (0, 0);
    let range = v.history_range();
    if v.page == Page::History {
        rows.extend(history_heatmap_card(board, range, now, width, v.mono));
    }

    for (index, a) in board.accounts.iter().enumerate() {
        let start = rows.len();
        let active = index == v.selected;
        let accent = tint(a.reading.provider);
        let surface = if active {
            blend(CARD_ACTIVE_BG, accent, 0.07)
        } else {
            CARD_BG
        };

        rows.push(card_frame_top(width, accent, active));
        rows.push(wrap_card_row(
            card_header(&a.reading, inner, active, now, surface, v.mono),
            width,
            accent,
            active,
            surface,
        ));
        rows.push(card_divider(width, accent, active, surface));

        match v.page {
            Page::Usage => {
                for line in usage_card_rows(a, v, now, inner, surface) {
                    rows.push(wrap_card_row(line, width, accent, active, surface));
                }
            }
            Page::History => {
                for line in history_card_rows(a, now, inner, true, range) {
                    rows.push(wrap_card_row(line, width, accent, active, surface));
                }
            }
            Page::Insights => {
                let list = insights(&a.reading, now);
                for (i, item) in list.into_iter().enumerate() {
                    if i > 0 {
                        rows.push(card_blank(width, accent, active, surface));
                    }
                    let prefix = if v.mono {
                        vec![space(2), text(format!("{}  ", item.badge.trim()), item.color)]
                    } else {
                        let badge_bg = blend(surface, item.color, if item.alert { 0.24 } else { 0.16 });
                        vec![
                            space(2),
                            pill(format!(" {} ", item.badge), item.color, badge_bg, item.alert),
                            space(2),
                        ]
                    };
                    let msg_color = if item.color == DIM { DIM } else { item.color };
                    for line in wrapped_pieces(prefix, &item.message, msg_color, inner) {
                        rows.push(wrap_card_row(line, width, accent, active, surface));
                    }
                }
            }
            Page::Agents | Page::Resets | Page::Help => {}
        }

        rows.push(card_frame_bottom(width, accent, active));
        if active {
            selected = (start, rows.len());
        }
        if index + 1 < board.accounts.len() {
            rows.push(DeckRow::space());
        }
    }

    if matches!(v.page, Page::Usage | Page::Insights)
        && let Some(ref agents) = board.local_agents
        && agents.has_activity()
    {
        if !board.accounts.is_empty() {
            rows.push(DeckRow::space());
        }
        let mut active_names = Vec::new();
        if agents.claude_code.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("CLAUDE CODE");
        }
        if agents.codex.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("CODEX");
        }
        if agents.gemini_cli.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("GEMINI CLI");
        }
        if agents.opencode.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("OPENCODE");
        }
        let title = format!("✦  LOCAL AGENTS · {} (7D)", active_names.join(" + "));
        rows.push(card_frame_top(width, VIOLET, false));
        rows.push(wrap_card_row(
            Line::from(vec![space(2), bold(title, VIOLET)]),
            width,
            VIOLET,
            false,
            CARD_BG,
        ));
        rows.push(card_divider(width, VIOLET, false, CARD_BG));
        let cache_str = agents
            .cache_hit_percent_7d()
            .map(|c| format!("  ·  {}% cache", c.round() as u64))
            .unwrap_or_default();
        let summary_line = format!(
            "24h: {} sess, {} tok  ·  7d: {} sess, {} tok{cache_str}  ·  ~${:.0} API equiv.",
            agents.sessions_24h(),
            fmt_tokens(agents.tokens_24h()),
            agents.sessions_7d(),
            fmt_tokens(agents.tokens_7d()),
            agents.estimated_api_usd_7d(),
        );
        let inner_w = width.saturating_sub(2);
        for line in wrapped_pieces(vec![space(2)], &summary_line, SILVER, inner_w) {
            rows.push(wrap_card_row(line, width, VIOLET, false, CARD_BG));
        }
        if !agents.top_repos_7d.is_empty() {
            let repo_list: Vec<String> = agents
                .top_repos_7d
                .iter()
                .take(4)
                .map(|r| format!("{} ({})", r.name, fmt_tokens(r.total_tokens())))
                .collect();
            let repo_line = format!("Top repos: {}", repo_list.join("  ·  "));
            for line in wrapped_pieces(vec![space(2)], &repo_line, DIM, inner_w) {
                rows.push(wrap_card_row(line, width, VIOLET, false, CARD_BG));
            }
        }
        rows.push(card_frame_bottom(width, VIOLET, false));
    }

    if board.accounts.is_empty() {
        rows.push(DeckRow::space());
        rows.push(card_frame_top(width, BLUE, true));
        rows.push(wrap_card_row(
            Line::from(vec![
                space(2),
                bold(
                    if v.refreshing {
                        format!("{}  Reading usage…", cosmos::spinner_glyph(v.anim_ms))
                    } else {
                        "✦  No readings available".into()
                    },
                    INK,
                ),
            ]),
            width,
            BLUE,
            true,
            CARD_ACTIVE_BG,
        ));
        if !v.refreshing {
            rows.push(card_blank(width, BLUE, true, CARD_ACTIVE_BG));
            for (msg, col) in [
                ("Connect an account in PULSARBAR and refresh.", SILVER),
                ("Try pulsarbar --live for installed provider CLIs.", BLUE),
                ("Use pulsarbar --demo to explore offline.", DIM),
            ] {
                for line in wrapped_pieces(vec![space(2)], msg, col, inner) {
                    rows.push(wrap_card_row(line, width, BLUE, true, CARD_ACTIVE_BG));
                }
                rows.push(card_blank(width, BLUE, true, CARD_ACTIVE_BG));
            }
            rows.pop();
        }
        rows.push(card_frame_bottom(width, BLUE, true));
    }

    (rows, selected.0, selected.1)
}

// Compact fallback renderer for very narrow or very short terminals (e.g. 44x13).
fn compact_content(
    board: &Dashboard,
    v: &View,
    now: Time,
    width: usize,
) -> (Vec<DeckRow>, usize, usize) {
    if v.page == Page::Help {
        let rows = [
            ("↑ ↓ / j k", "Select an account"),
            ("Tab / Shift+Tab", "Switch dashboard pages"),
            ("u / d", "Toggle left/used & dates"),
            ("r / a", "Refresh / toggle motion"),
            ("? / Esc / q", "Help / back / quit"),
        ]
        .into_iter()
        .flat_map(|(k, d)| {
            wrapped_pieces(vec![space(2), bold(format!("{k:<16}"), BLUE)], d, DIM, width)
                .into_iter()
                .map(DeckRow::plain)
        })
        .collect();
        return (rows, 0, 0);
    }

    if v.page == Page::Agents {
        let mut rows = Vec::new();
        if let Some(ref agents) = board.local_agents
            && agents.has_activity()
        {
            rows.push(DeckRow::plain(Line::from(vec![
                space(2),
                bold(
                    format!(
                        "7d: {} sess · {} tok · ~${:.2}",
                        agents.sessions_7d(),
                        fmt_tokens(agents.tokens_7d()),
                        agents.estimated_api_usd_7d()
                    ),
                    VIOLET,
                ),
            ])));
            for repo in agents.top_repos_7d.iter().take(6) {
                rows.push(DeckRow::plain(ends(
                    vec![space(2), text(fit(&repo.name, width.saturating_sub(14)), INK)],
                    vec![text(fmt_tokens(repo.total_tokens()), DIM)],
                    width,
                )));
            }
        } else {
            rows.push(DeckRow::plain(Line::from(vec![
                space(2),
                text("No local agent sessions (7d).", DIM),
            ])));
        }
        return (rows, 0, 0);
    }
    if v.page == Page::Resets {
        let items = collect_upcoming_resets(board, now);
        let mut rows = Vec::new();
        if items.is_empty() {
            rows.push(DeckRow::plain(Line::from(vec![
                space(2),
                text("No upcoming resets.", DIM),
            ])));
        } else {
            for e in items.iter().take(12) {
                let w = until(e.at, now, v.absolute);
                rows.push(DeckRow::plain(ends(
                    vec![
                        space(2),
                        bold(fit(&w, 10), BLUE),
                        text(fit(&e.title, width.saturating_sub(22)), INK),
                    ],
                    vec![text(e.detail.clone(), DIM)],
                    width,
                )));
            }
        }
        return (rows, 0, 0);
    }

    let mut rows = Vec::new();
    let mut selected = (0, 0);
    let (label, bar_n, reset_w) = compact_widths(width, v.absolute);

    for (index, a) in board.accounts.iter().enumerate() {
        let start = rows.len();
        let active = index == v.selected;
        let r = &a.reading;
        let c = tint(r.provider);
        let mut title = r.title();
        if let Some(plan) = &r.plan {
            title += &format!("  ·  {plan}");
        }
        let status = age(r, now);
        let max_t = width.saturating_sub(status.width() + 3);
        let header = ends(
            vec![
                bold(if active { "› " } else { "  " }, c),
                bold(fit(&title, max_t), c),
            ],
            vec![text(status, if r.stale(now) { AMBER } else { DIM })],
            width,
        );
        rows.push(if active {
            DeckRow::card(header, CARD_ACTIVE_BG)
        } else {
            DeckRow::plain(header)
        });

        match v.page {
            Page::Usage => {
                for w in &r.limits {
                    let pct = percent(w.percent(v.left));
                    let col = if w.used >= 90. {
                        RED
                    } else if w.used >= 75. {
                        AMBER
                    } else {
                        c
                    };
                    let at = when(w, now, v.absolute);
                    let tc = if w.reset.is_some_and(|t| t <= now) {
                        AMBER
                    } else {
                        DIM
                    };
                    if width < 70 {
                        rows.push(DeckRow::plain(ends(
                            vec![space(2), text(fit(&w.name, width.saturating_sub(10)), INK)],
                            vec![bold(pct, col)],
                            width,
                        )));
                        let mut line = vec![space(2)];
                        line.extend(meter(
                            w,
                            v.left,
                            now,
                            col,
                            VOID,
                            width.saturating_sub(reset_w + 4).max(4),
                        ));
                        rows.push(DeckRow::plain(ends(
                            line,
                            vec![text(fit(&at, reset_w).trim_end().to_string(), tc)],
                            width,
                        )));
                    } else {
                        let mut line = vec![space(2), text(fit(&w.name, label), INK), space(2)];
                        line.extend(meter(w, v.left, now, col, VOID, bar_n));
                        line.push(bold(format!(" {pct:>6}"), col));
                        rows.push(DeckRow::plain(ends(
                            line,
                            vec![text(fit(&at, reset_w).trim_end().to_string(), tc)],
                            width,
                        )));
                    }
                }
            }
            Page::History => {
                for line in history_card_rows(a, now, width, false, v.history_range()) {
                    rows.push(DeckRow::plain(line));
                }
            }
            Page::Insights => {
                for item in insights(r, now) {
                    for line in wrapped_pieces(vec![space(2)], &item.message, item.color, width) {
                        rows.push(DeckRow::plain(line));
                    }
                }
            }
            Page::Agents | Page::Resets | Page::Help => {}
        }

        if active {
            selected = (start, rows.len());
        }
        if index + 1 < board.accounts.len() {
            rows.push(DeckRow::space());
        }
    }

    if matches!(v.page, Page::Usage | Page::Insights)
        && let Some(ref agents) = board.local_agents
        && agents.has_activity()
    {
        if !board.accounts.is_empty() {
            rows.push(DeckRow::space());
        }
        let mut active_names = Vec::new();
        if agents.claude_code.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("CLAUDE CODE");
        }
        if agents.codex.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("CODEX");
        }
        if agents.gemini_cli.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("GEMINI CLI");
        }
        if agents.opencode.as_ref().is_some_and(|c| c.has_activity()) {
            active_names.push("OPENCODE");
        }
        let title = format!("✦  LOCAL AGENTS · {} (7D)", active_names.join(" + "));
        rows.push(card_frame_top(width, VIOLET, false));
        rows.push(wrap_card_row(
            Line::from(vec![space(2), bold(title, VIOLET)]),
            width,
            VIOLET,
            false,
            CARD_BG,
        ));
        rows.push(card_divider(width, VIOLET, false, CARD_BG));
        let cache_str = agents
            .cache_hit_percent_7d()
            .map(|c| format!("  ·  {}% cache", c.round() as u64))
            .unwrap_or_default();
        let summary_line = format!(
            "24h: {} sess, {} tok  ·  7d: {} sess, {} tok{cache_str}  ·  ~${:.0} API equiv.",
            agents.sessions_24h(),
            fmt_tokens(agents.tokens_24h()),
            agents.sessions_7d(),
            fmt_tokens(agents.tokens_7d()),
            agents.estimated_api_usd_7d(),
        );
        let inner_w = width.saturating_sub(2);
        for line in wrapped_pieces(vec![space(2)], &summary_line, SILVER, inner_w) {
            rows.push(wrap_card_row(line, width, VIOLET, false, CARD_BG));
        }
        if !agents.top_repos_7d.is_empty() {
            let repo_list: Vec<String> = agents
                .top_repos_7d
                .iter()
                .take(4)
                .map(|r| format!("{} ({})", r.name, fmt_tokens(r.total_tokens())))
                .collect();
            let repo_line = format!("Top repos: {}", repo_list.join("  ·  "));
            for line in wrapped_pieces(vec![space(2)], &repo_line, DIM, inner_w) {
                rows.push(wrap_card_row(line, width, VIOLET, false, CARD_BG));
            }
        }
        rows.push(card_frame_bottom(width, VIOLET, false));
    }

    if board.accounts.is_empty() {
        rows.push(DeckRow::space());
        rows.push(DeckRow::plain(Line::from(bold(
            if v.refreshing {
                "  Reading usage…"
            } else {
                "  No readings available"
            },
            INK,
        ))));
    }

    (rows, selected.0, selected.1)
}

fn telemetry_summary(board: &Dashboard, now: Time) -> (String, Color) {
    if board.accounts.is_empty() {
        return ("Awaiting orbital readings".into(), DIM);
    }
    let count = board.accounts.len();
    let svc = if count == 1 { "service" } else { "services" };
    let mut alerts = 0usize;
    let mut peak: Option<(f64, String)> = None;
    for a in &board.accounts {
        for item in insights(&a.reading, now) {
            if item.alert {
                alerts += 1;
            }
        }
        for w in &a.reading.limits {
            if peak.as_ref().is_none_or(|(p, _)| w.used > *p) {
                peak = Some((w.used, a.reading.provider.name().into()));
            }
        }
    }
    let mut parts = vec![format!("{count} {svc}")];
    if let Some((pct, name)) = peak {
        parts.push(format!("Peak {} ({name})", percent(pct)));
    }
    if alerts > 0 {
        let word = if alerts == 1 { "alert" } else { "alerts" };
        parts.push(format!("{alerts} {word}"));
        (parts.join("  ·  "), AMBER)
    } else {
        parts.push("All orbits nominal".into());
        (parts.join("  ·  "), SILVER)
    }
}

fn paint_line_on_buf(
    buf: &mut Buffer,
    line: &Row,
    x0: u16,
    y: u16,
    width: u16,
    bg: Option<Color>,
    mono: bool,
) {
    if width == 0 {
        return;
    }
    if let Some(fill) = bg {
        let style = if mono {
            Style::default()
        } else {
            Style::default().bg(fill)
        };
        for x in x0..x0 + width {
            buf[(x, y)].set_symbol(" ").set_style(style);
        }
    }
    let mut cx = x0;
    let limit = x0 + width;
    for span in &line.spans {
        let mut style = if mono { Style::default() } else { span.style };
        if !mono
            && style.bg.is_none()
            && let Some(fill) = bg
        {
            style.bg = Some(fill);
        }
        for ch in span.content.chars() {
            let cw = ch.width().unwrap_or(0);
            if cw == 0 {
                continue;
            }
            if cx + cw as u16 > limit {
                return;
            }
            let cell = &mut buf[(cx, y)];
            let mut s = [0u8; 4];
            let sym = ch.encode_utf8(&mut s);
            if mono {
                cell.set_symbol(sym).set_style(Style::default());
            } else {
                let final_bg = style.bg.unwrap_or(cell.bg);
                let final_fg = style.fg.unwrap_or(INK);
                cell.set_symbol(sym)
                    .set_style(style.fg(final_fg).bg(final_bg));
            }
            for extra in 1..cw {
                if cx + extra as u16 >= limit {
                    break;
                }
                buf[(cx + extra as u16, y)].set_symbol("");
            }
            cx += cw as u16;
        }
    }
}

fn clear_sky_halo(buf: &mut Buffer, x0: u16, y: u16, len: u16, max_x: u16) {
    let start = x0.saturating_sub(1);
    let end = (x0 + len + 1).min(max_x);
    for x in start..end {
        let bg = buf[(x, y)].bg;
        buf[(x, y)].set_symbol(" ").set_style(Style::default().bg(bg));
    }
}

fn draw_hero_banner(
    buf: &mut Buffer,
    sky: Rect,
    content_x: u16,
    content_w: u16,
    board: &Dashboard,
    v: &View,
    now: Time,
) {
    let hero_h = sky.height;
    let emblem_w: u16 = if hero_h >= 7 {
        22
    } else if hero_h >= 6 {
        19
    } else {
        16
    };
    let emblem = Rect::new(content_x, sky.y, emblem_w.min(content_w / 3), hero_h);
    let logo_cx = (emblem.x.saturating_sub(sky.x)) as f64 + emblem.width as f64 * 0.5;
    let logo_cy = (emblem.y.saturating_sub(sky.y)) as f64 + emblem.height as f64 * 0.5;

    cosmos::paint_hero_sky(buf, sky, logo_cx, logo_cy, v.anim_ms, v.mono);
    cosmos::paint_pulsar_emblem(buf, emblem, sky, v.anim_ms, v.refreshing, v.mono);

    let text_x = emblem.x + emblem.width + 3;
    let text_w = (content_x + content_w).saturating_sub(text_x);
    if text_w < 20 {
        return;
    }
    let max_x = sky.x + sky.width;

    // Row 1: Wordmark + status pill
    let title_y = sky.y + 1;
    let (status_glyph, status_label, status_color) = if v.refreshing {
        (cosmos::spinner_glyph(v.anim_ms), "Refreshing…", AMBER)
    } else if v.demo {
        ("◈", "Demo data", AMBER)
    } else if v.live {
        (cosmos::pulse_dot(v.anim_ms), "Live + saved", MINT)
    } else {
        (cosmos::pulse_dot(v.anim_ms), "Local history", MINT)
    };

    let wide_brand = text_w >= 54;
    let mut left_title = if wide_brand {
        vec![bold("P U L S A R", INK), space(2), bold("B A R", BLUE)]
    } else {
        vec![bold("PULSAR", INK), bold("BAR", BLUE)]
    };
    if text_w >= 46 {
        left_title.push(space(2));
        if v.mono {
            left_title.push(text(concat!("v", env!("CARGO_PKG_VERSION")), DIM));
        } else {
            left_title.push(pill(
                concat!(" v", env!("CARGO_PKG_VERSION"), " "),
                SILVER,
                blend(VOID, PULSAR_BLUE, 0.24),
                false,
            ));
        }
    }

    let mut right_status = Vec::new();
    if v.paused && !v.mono {
        right_status.push(pill(" PAUSED ", DIM, blend(VOID, BORDER, 0.5), false));
        right_status.push(space(1));
    }
    if v.mono {
        right_status.push(text(format!("{status_glyph} {status_label}"), status_color));
    } else {
        let badge_bg = blend(VOID, status_color, 0.20);
        right_status.push(pill(
            format!(" {status_glyph} {status_label} "),
            status_color,
            badge_bg,
            true,
        ));
    }

    let left_w: usize = left_title.iter().map(Span::width).sum();
    clear_sky_halo(buf, text_x, title_y, (left_w as u16).min(text_w), max_x);
    paint_line_on_buf(
        buf,
        &Line::from(left_title),
        text_x,
        title_y,
        text_w,
        None,
        v.mono,
    );
    let right_w: usize = right_status.iter().map(Span::width).sum();
    if left_w + right_w + 2 <= text_w as usize {
        let rx = text_x + text_w - right_w as u16;
        clear_sky_halo(buf, rx, title_y, right_w as u16, max_x);
        paint_line_on_buf(
            buf,
            &Line::from(right_status),
            rx,
            title_y,
            right_w as u16,
            None,
            v.mono,
        );
    }

    // Row 2: Live telemetry subtitle
    let sub_y = sky.y + 2;
    let (summary, summary_col) = telemetry_summary(board, now);
    let sub_text = fit(&summary, summary.width().min(text_w.saturating_sub(2) as usize));
    let sub_line = Line::from(vec![text("✦ ", PULSAR_BLUE), text(sub_text, summary_col)]);
    let sub_w: usize = sub_line.spans.iter().map(Span::width).sum();
    clear_sky_halo(buf, text_x, sub_y, (sub_w as u16).min(text_w), max_x);
    paint_line_on_buf(buf, &sub_line, text_x, sub_y, text_w, None, v.mono);

    // Lower row of hero: Navigation pills + active mode chips
    let nav_y = sky.y + hero_h.saturating_sub(2).max(3);
    let mut tabs = Vec::new();
    for (page, icon, name) in [
        (Page::Usage, "◈", "Usage"),
        (Page::History, "◷", "History"),
        (Page::Insights, "✦", "Insights"),
        (Page::Agents, "⌘", "Agents"),
        (Page::Resets, "↻", "Resets"),
    ] {
        if v.page == page {
            if v.mono {
                tabs.push(bold(format!("[{name}]"), INK));
            } else {
                tabs.push(pill(format!(" {icon} {name} "), VOID, BLUE, true));
            }
        } else if v.mono {
            tabs.push(text(format!(" {name} "), DIM));
        } else {
            tabs.push(pill(
                format!(" {icon} {name} "),
                SILVER,
                blend(VOID, BORDER, 0.45),
                false,
            ));
        }
        tabs.push(space(1));
    }
    if v.page == Page::Help {
        if v.mono {
            tabs.push(bold("[Help]", INK));
        } else {
            tabs.push(pill(" ? Help ", VOID, VIOLET, true));
        }
    }
    let tabs_w: usize = tabs.iter().map(Span::width).sum();
    clear_sky_halo(buf, text_x, nav_y, (tabs_w as u16).min(text_w), max_x);
    paint_line_on_buf(buf, &Line::from(tabs), text_x, nav_y, text_w, None, v.mono);

    let mode_label = if v.left { "LEFT %" } else { "USED %" };
    let date_label = if v.absolute { "LOCAL" } else { "REL" };
    let mode_spans = if v.mono {
        vec![text(format!("{mode_label} · {date_label}"), DIM)]
    } else {
        vec![
            pill(
                format!(" {mode_label} "),
                BLUE,
                blend(VOID, PULSAR_BLUE, 0.18),
                false,
            ),
            space(1),
            pill(
                format!(" {date_label} "),
                DIM,
                blend(VOID, BORDER, 0.35),
                false,
            ),
        ]
    };
    let mode_w: usize = mode_spans.iter().map(Span::width).sum();
    if text_w as usize >= mode_w + tabs_w + 2 {
        let mx = text_x + text_w - mode_w as u16;
        clear_sky_halo(buf, mx, nav_y, mode_w as u16, max_x);
        paint_line_on_buf(
            buf,
            &Line::from(mode_spans),
            mx,
            nav_y,
            mode_w as u16,
            None,
            v.mono,
        );
    }
}

fn compact_nav(v: &View, width: usize) -> Row {
    let status = if v.refreshing {
        "Refreshing…"
    } else if v.demo {
        "Demo data"
    } else if v.live {
        "Live + saved"
    } else {
        "Local history"
    };
    let mut l = vec![
        bold(
            if v.demo && width < 56 {
                "DEMO".into()
            } else if v.mono {
                "PULSAR".into()
            } else {
                format!("{} PULSAR", cosmos::pulsar_mini_glyph(v.anim_ms))
            },
            INK,
        ),
        bold(if v.demo && width < 56 { "" } else { "BAR" }, BLUE),
        space(if width < 45 { 1 } else { 3 }),
    ];
    for (page, name) in [
        (Page::Usage, "Usage"),
        (Page::History, "History"),
        (Page::Insights, "Insights"),
        (Page::Agents, "Agents"),
        (Page::Resets, "Resets"),
    ] {
        if v.page == page {
            if v.mono {
                l.push(bold(format!("[{name}]"), INK));
            } else {
                l.push(pill(format!(" {name} "), VOID, BLUE, true));
            }
        } else {
            l.push(text(format!(" {name} "), DIM));
        }
        l.push(space(1));
    }
    if v.page == Page::Help {
        l.truncate(3);
        l.push(bold("Keyboard help", BLUE));
    }
    ends(
        l,
        vec![text(
            status,
            if v.demo || v.refreshing { AMBER } else { MINT },
        )],
        width,
    )
}

fn footer_hint(v: &View, width: usize, right_meta: Option<String>, fancy: bool) -> Row {
    let mut l = Vec::new();
    let keys = if v.page == Page::Help {
        vec![("Esc", "Back"), ("q", "Quit")]
    } else {
        vec![
            ("q", "Quit"),
            ("?", "Help"),
            ("Tab", "Page"),
            ("↑↓", "Select"),
            ("u", if v.left { "Used" } else { "Left" }),
            ("d", "Dates"),
            ("r", "Refresh"),
            ("a", if v.paused { "Play" } else { "Pause" }),
        ]
    };
    let chip_bg = blend(DECK, PULSAR_BLUE, 0.22);
    let mut used = right_meta.as_ref().map_or(0, |s| s.width() + 2);
    for (key, action) in keys {
        let extra = if fancy && !v.mono { 5 } else { 3 };
        let step = key.width() + action.width() + extra;
        if used + step > width {
            break;
        }
        used += step;
        if fancy && !v.mono {
            l.extend([
                pill(format!(" {key} "), BLUE, chip_bg, true),
                text(format!(" {action}  "), SILVER),
            ]);
        } else {
            l.extend([bold(key, BLUE), text(format!(" {action}  "), INK)]);
        }
    }
    ends(l, vec![text(right_meta.unwrap_or_default(), DIM)], width)
}

fn paint_scrollbar(
    buf: &mut Buffer,
    x: u16,
    y0: u16,
    height: usize,
    scroll: usize,
    total: usize,
    mono: bool,
) {
    if height < 3 || total <= height {
        return;
    }
    let thumb_len = ((height * height) / total).clamp(2, height);
    let max_scroll = total.saturating_sub(height).max(1);
    let max_pos = height.saturating_sub(thumb_len);
    let thumb_start = (scroll * max_pos + max_scroll / 2) / max_scroll;
    for i in 0..height {
        let y = y0 + i as u16;
        let in_thumb = i >= thumb_start && i < thumb_start + thumb_len;
        let cell = &mut buf[(x, y)];
        let bg = cell.bg;
        if mono {
            cell.set_symbol(if in_thumb { "┃" } else { "│" })
                .set_style(Style::default());
        } else if in_thumb {
            cell.set_symbol("┃")
                .set_style(Style::default().fg(BLUE).bg(bg));
        } else {
            cell.set_symbol("│")
                .set_style(Style::default().fg(RULE).bg(bg));
        }
    }
}

pub fn draw(frame: &mut Frame, board: &Dashboard, v: &mut View, now: Time) {
    let area = frame.area();
    let width = area.width.saturating_sub(4) as usize;
    let height = area.height as usize;

    if width < 40 || height < 10 {
        frame.render_widget(
            Paragraph::new("PULSARBAR\nResize to 44 × 10\nq  Quit").style(if v.mono {
                Style::default()
            } else {
                Style::default().fg(INK).bg(VOID)
            }),
            area,
        );
        return;
    }

    let full_cosmic = area.height >= 19 && area.width >= 58;
    let hero_h: u16 = if !full_cosmic {
        0
    } else if area.height >= 28 {
        7
    } else if area.height >= 23 {
        6
    } else {
        5
    };
    let buf = frame.buffer_mut();
    cosmos::paint_deep_space(buf, area, hero_h, v.anim_ms, v.mono);

    if !full_cosmic {
        // Compact mode: sleek layout for small terminals (44x10 .. 57x18).
        let x0 = area.x + 2;
        paint_line_on_buf(
            buf,
            &compact_nav(v, width),
            x0,
            area.y,
            width as u16,
            Some(VOID),
            v.mono,
        );
        paint_line_on_buf(
            buf,
            &heading(v, width, false),
            x0,
            area.y + 2,
            width as u16,
            None,
            v.mono,
        );
        let start = 3usize;
        let messages = board.notices.len().min(3);
        let capacity = height.saturating_sub(start + messages + 2);
        let (rows, focus, end) = compact_content(board, v, now, width);
        v.scroll = v.scroll.min(rows.len().saturating_sub(capacity));
        if v.follow {
            if focus < v.scroll {
                v.scroll = focus;
            } else if end > v.scroll + capacity {
                v.scroll = focus.min(end.saturating_sub(capacity));
            }
            v.follow = false;
        }
        v.scroll = v.scroll.min(rows.len().saturating_sub(capacity));
        for (i, row) in rows.iter().skip(v.scroll).take(capacity).enumerate() {
            paint_line_on_buf(
                buf,
                &row.line,
                x0,
                area.y + (start + i) as u16,
                width as u16,
                row.bg,
                v.mono,
            );
        }
        for (i, message) in board.notices.iter().take(messages).enumerate() {
            let notice = Line::from(text(message.clone(), AMBER));
            paint_line_on_buf(
                buf,
                &notice,
                x0,
                area.y + (height - 2 - messages + i) as u16,
                width as u16,
                None,
                v.mono,
            );
        }
        let range = (rows.len() > capacity)
            .then(|| format!("{}–{} / {}", v.scroll + 1, v.scroll + capacity, rows.len()));
        paint_line_on_buf(
            buf,
            &footer_hint(v, width, range, false),
            x0,
            area.y + (height - 1) as u16,
            width as u16,
            Some(DECK),
            v.mono,
        );
        return;
    }

    // Full Cosmic Mode: centered observatory layout on ultra-wide terminals.
    let max_deck_w: u16 = 124;
    let content_w = area.width.saturating_sub(6).min(max_deck_w).max(52);
    let content_x = area.x + (area.width.saturating_sub(content_w)) / 2;

    let sky = Rect::new(area.x, area.y, area.width, hero_h);
    draw_hero_banner(buf, sky, content_x, content_w, board, v, now);

    let active_accent = board
        .accounts
        .get(v.selected)
        .map_or(BLUE, |a| tint(a.reading.provider));
    let horizon_y = area.y + hero_h;
    cosmos::paint_horizon(
        buf,
        horizon_y,
        content_x,
        content_w,
        v.anim_ms,
        active_accent,
        v.mono,
    );

    let subhead_y = horizon_y + 2;
    paint_line_on_buf(
        buf,
        &heading(v, content_w as usize, true),
        content_x,
        subhead_y,
        content_w,
        None,
        v.mono,
    );

    let start_y = (subhead_y + 2) as usize;
    let messages = board.notices.len().min(3);
    let footer_reserve = 2usize; // 1 dock rule + 1 dock bar
    let notice_reserve = if messages > 0 { messages + 1 } else { 0 };
    let capacity = (area.y as usize + height)
        .saturating_sub(start_y + footer_reserve + notice_reserve);

    let page_tag = match v.page {
        Page::Usage => 0u8,
        Page::History => 1,
        Page::Insights => 2,
        Page::Agents => 3,
        Page::Resets => 4,
        Page::Help => 5,
    };
    let minute_bucket = now.timestamp() / 60;
    let cache_key = (
        v.data_rev,
        page_tag,
        v.selected,
        v.left,
        v.absolute,
        v.history_range(),
        content_w as usize,
        v.mono,
        minute_bucket,
    );
    if v.deck_cache_key != Some(cache_key) {
        v.deck_cache = deck_content(board, v, now, content_w as usize);
        v.deck_cache_key = Some(cache_key);
    }
    let (rows, focus, end) = (&v.deck_cache.0, v.deck_cache.1, v.deck_cache.2);
    v.scroll = v.scroll.min(rows.len().saturating_sub(capacity));
    if v.follow {
        if focus < v.scroll {
            v.scroll = focus;
        } else if end > v.scroll + capacity {
            v.scroll = focus.min(end.saturating_sub(capacity));
        }
        v.follow = false;
    }
    v.scroll = v.scroll.min(rows.len().saturating_sub(capacity));

    for (i, row) in rows.iter().skip(v.scroll).take(capacity).enumerate() {
        let y = (start_y + i) as u16;
        if y >= area.y + area.height {
            break;
        }
        paint_line_on_buf(buf, &row.line, content_x, y, content_w, row.bg, v.mono);
    }

    // Sleek vertical scrollbar in the right deep-space gutter when scrollable.
    if rows.len() > capacity && content_x + content_w + 1 < area.x + area.width {
        paint_scrollbar(
            buf,
            content_x + content_w + 1,
            start_y as u16,
            capacity,
            v.scroll,
            rows.len(),
            v.mono,
        );
    }

    // Notices above footer dock
    let dock_rule_y = area.y + area.height - 2;
    let dock_y = area.y + area.height - 1;
    for (i, message) in board.notices.iter().take(messages).enumerate() {
        let y = dock_rule_y.saturating_sub((messages - i) as u16);
        let notice = Line::from(vec![
            bold("▲ ", AMBER),
            text(message.clone(), AMBER),
        ]);
        paint_line_on_buf(buf, &notice, content_x, y, content_w, Some(VOID), v.mono);
    }

    // Full-width subtle footer dock separator + dark glass dock bar
    for x in area.x..area.x + area.width {
        let bg = buf[(x, dock_rule_y)].bg;
        if v.mono {
            buf[(x, dock_rule_y)]
                .set_symbol("─")
                .set_style(Style::default());
        } else {
            buf[(x, dock_rule_y)]
                .set_symbol("─")
                .set_style(Style::default().fg(RULE).bg(bg));
        }
        if !v.mono {
            buf[(x, dock_y)]
                .set_symbol(" ")
                .set_style(Style::default().bg(DECK));
        }
    }

    let meta = {
        let mut parts = Vec::new();
        if !board.accounts.is_empty() && v.page != Page::Help {
            parts.push(format!("{}/{}", v.selected + 1, board.accounts.len()));
        }
        if rows.len() > capacity {
            parts.push(format!(
                "{}–{} / {}",
                v.scroll + 1,
                (v.scroll + capacity).min(rows.len()),
                rows.len()
            ));
        }
        (!parts.is_empty()).then(|| parts.join("  ·  "))
    };

    paint_line_on_buf(
        buf,
        &footer_hint(v, content_w as usize, meta, true),
        content_x,
        dock_y,
        content_w,
        Some(DECK),
        v.mono,
    );
}

pub fn report(board: &Dashboard, v: &View, now: Time) -> String {
    let mut result = String::from("PULSARBAR");
    if v.demo {
        result.push_str("  ·  DEMO DATA")
    }
    if v.page == Page::History {
        result.push_str("  ·  Weekly peaks and recorded costs")
    }
    result.push('\n');
    for a in &board.accounts {
        let r = &a.reading;
        result.push_str(&format!(
            "\n{}{}  ·  {}\n",
            r.title(),
            r.plan
                .as_ref()
                .map_or(String::new(), |p| format!("  ·  {p}")),
            age(r, now)
        ));
        if v.page == Page::History {
            for line in history_card_rows(a, now, 104, false, v.history_range()) {
                for span in line.spans {
                    result.push_str(&span.content)
                }
                result.push('\n')
            }
            continue;
        }
        for w in &r.limits {
            let pct = percent(w.percent(v.left));
            result.push_str(&format!(
                "  {}  {pct} {}  ·  {} {}\n",
                w.name,
                if v.left { "left" } else { "used" },
                if !v.absolute && w.reset.is_some_and(|t| t > now) {
                    "Resets in"
                } else {
                    "Reset"
                },
                when(w, now, v.absolute)
            ));
        }
        for d in details(r, now, v.absolute) {
            result.push_str(&format!("  {d}\n"))
        }
    }
    if let Some(ref agents) = board.local_agents
        && agents.has_activity()
    {
        let cache = agents
            .cache_hit_percent_7d()
            .map(|c| format!("  ·  {}% cache", c.round() as u64))
            .unwrap_or_default();
        result.push_str(&format!(
            "\nLocal Agents (24h / 7d)\n  24h: {} sessions, {} tok  ·  7d: {} sessions, {} tok{cache}  ·  ~${:.2} API equiv.\n",
            agents.sessions_24h(),
            fmt_tokens(agents.tokens_24h()),
            agents.sessions_7d(),
            fmt_tokens(agents.tokens_7d()),
            agents.estimated_api_usd_7d(),
        ));
        if !agents.top_repos_7d.is_empty() {
            let repos: Vec<String> = agents
                .top_repos_7d
                .iter()
                .take(4)
                .map(|r| format!("{} ({})", r.name, fmt_tokens(r.total_tokens())))
                .collect();
            result.push_str(&format!("  Top repos: {}\n", repos.join(", ")));
        }
    }
    for notice in &board.notices {
        result.push_str(&format!("\n{notice}\n"))
    }
    result
}

fn fmt_tokens(n: u64) -> String {
    if n >= 1_000_000_000 {
        format!("{:.2}B", n as f64 / 1e9)
    } else if n >= 1_000_000 {
        format!("{:.1}M", n as f64 / 1e6)
    } else if n >= 1_000 {
        format!("{}k", n / 1000)
    } else {
        n.to_string()
    }
}

struct StatusBarSummary {
    icon: &'static str,
    peak_used: Option<f64>,
    display_pct: Option<f64>,
    provider: String,
    window: String,
    alerts: usize,
    unused: usize,
    status: &'static str,
    tooltip_lines: Vec<String>,
}

fn summarize_status_bar(board: &Dashboard, v: &View, now: Time) -> StatusBarSummary {
    let mut peak_used: Option<f64> = None;
    let mut peak_provider = String::new();
    let mut peak_window = String::new();
    let mut alerts = 0usize;
    let mut unused = 0usize;
    let mut tooltip_lines = vec!["PULSARBAR".to_string()];
    let has_fresh = board.accounts.iter().any(|a| !a.reading.stale(now));

    for a in &board.accounts {
        let r = &a.reading;
        let items = insights(r, now);
        for item in &items {
            if item.alert {
                alerts += 1;
            } else if item.badge.contains("PACE") || item.badge.contains("RESET") {
                unused += 1;
            }
        }
        // Keep Gemini native models separate from Antigravity 3P partner buckets for peak pressure.
        let has_native_gemini = r.provider == Provider::Gemini
            && r.limits
                .iter()
                .any(|w| w.name.to_ascii_lowercase().contains("gemini"));
        for w in &r.limits {
            let expired = w.reset.is_some_and(|t| t <= now);
            let is_partner_bucket =
                has_native_gemini && !w.name.to_ascii_lowercase().contains("gemini");
            let eligible_for_peak = !expired && !is_partner_bucket && (!has_fresh || !r.stale(now));
            if eligible_for_peak && peak_used.is_none_or(|p| w.used > p) {
                peak_used = Some(w.used);
                peak_provider = r.title();
                peak_window = w.name.clone();
            }
            let shown = percent(w.percent(v.left));
            let mode = if v.left { "left" } else { "used" };
            let note = w
                .pace(now)
                .map(|p| format!(" ({p})"))
                .unwrap_or_default();
            let label_prefix = if w
                .name
                .to_ascii_lowercase()
                .starts_with(&r.title().to_ascii_lowercase())
            {
                w.name.clone()
            } else {
                format!("{} · {}", r.title(), w.name)
            };
            tooltip_lines.push(format!("{}: {} {}{}", label_prefix, shown, mode, note));
        }
        if r.limits.is_empty() {
            for c in &r.credits {
                tooltip_lines.push(format!("{} · {}: {}", r.title(), c.name, c.value));
            }
        }
    }
    if board.accounts.is_empty() {
        tooltip_lines.push("No readings available".into());
    }
    let display_pct = peak_used.map(|u| if v.left { 100.0 - u } else { u });
    let status = if board.accounts.is_empty() {
        "empty"
    } else if peak_used.is_some_and(|p| p >= 90.0) {
        "critical"
    } else if alerts > 0 || peak_used.is_some_and(|p| p >= 75.0) {
        "warn"
    } else if unused > 0 {
        "unused"
    } else {
        "nominal"
    };
    let icon = match status {
        "critical" => "▲",
        "warn" => "◉",
        "empty" => "○",
        _ => "◈",
    };
    StatusBarSummary {
        icon,
        peak_used,
        display_pct,
        provider: peak_provider,
        window: peak_window,
        alerts,
        unused,
        status,
        tooltip_lines,
    }
}

pub fn waybar_json(board: &Dashboard, v: &View, now: Time) -> String {
    let s = summarize_status_bar(board, v, now);
    let label = match s.display_pct {
        Some(pct) => format!("{} {}", s.icon, percent(pct)),
        None => format!("{} —", s.icon),
    };
    let pct_int = s.display_pct.map(|p| p.round().clamp(0.0, 100.0) as u64).unwrap_or(0);
    let obj = serde_json::json!({
        "text": label,
        "alt": s.status,
        "tooltip": s.tooltip_lines.join("\n"),
        "class": [s.status],
        "percentage": pct_int,
    });
    format!("{obj}\n")
}

pub fn sketchybar_output(board: &Dashboard, v: &View, now: Time) -> String {
    let s = summarize_status_bar(board, v, now);
    // Strip quotes, escapes, newlines, control chars, and shell command-substitution chars (`$`, `` ` ``).
    let clean_kv = |input: &str| -> String {
        input
            .chars()
            .map(|c| {
                if c.is_control() || matches!(c, '"' | '\\' | '$' | '`') {
                    ' '
                } else {
                    c
                }
            })
            .collect()
    };
    let label = match s.display_pct {
        Some(pct) => percent(pct),
        None => "—".into(),
    };
    let detail = if s.provider.is_empty() {
        "No readings".to_string()
    } else if let Some(u) = s.peak_used {
        let prov = clean_kv(&s.provider);
        let win = clean_kv(&s.window);
        let heading = if win.to_ascii_lowercase().starts_with(&prov.to_ascii_lowercase()) {
            win
        } else {
            format!("{prov} · {win}")
        };
        format!(
            "{} {}",
            heading,
            percent(if v.left { 100.0 - u } else { u })
        )
    } else {
        clean_kv(&s.provider)
    };
    format!(
        "icon={} label=\"{}\" status={} alerts={} unused={} provider=\"{}\" detail=\"{}\"\n",
        s.icon,
        clean_kv(&label),
        s.status,
        s.alerts,
        s.unused,
        clean_kv(&s.provider),
        detail
    )
}

fn provider_short_code(name: &str) -> &'static str {
    let lower = name.to_ascii_lowercase();
    if lower.contains("claude") {
        "CLD"
    } else if lower.contains("codex") || lower.contains("chatgpt") {
        "CDX"
    } else if lower.contains("gemini") || lower.contains("antigravity") {
        "GEM"
    } else if lower.contains("amp") {
        "AMP"
    } else if lower.contains("grok") {
        "GRK"
    } else {
        "AI"
    }
}

pub fn tmux_output(board: &Dashboard, v: &View, now: Time) -> String {
    let s = summarize_status_bar(board, v, now);
    let color = match s.status {
        "critical" => "colour203",
        "warn" => "colour214",
        "unused" => "colour81",
        "empty" => "colour244",
        _ => "colour114",
    };
    match s.display_pct {
        Some(pct) => format!(
            "#[fg={color}]{} {} {}#[default]\n",
            s.icon,
            provider_short_code(&s.provider),
            percent(pct)
        ),
        None => format!("#[fg={color}]{} —#[default]\n", s.icon),
    }
}

pub fn starship_output(board: &Dashboard, v: &View, now: Time) -> String {
    let s = summarize_status_bar(board, v, now);
    match s.display_pct {
        Some(pct) => format!(
            "{} {} {}\n",
            s.icon,
            provider_short_code(&s.provider),
            percent(pct)
        ),
        None => String::new(),
    }
}

pub fn prompt_output(board: &Dashboard, v: &View, now: Time) -> String {
    starship_output(board, v, now)
}

/// Native single-line status bar for Claude Code's `statusLine` setting (`~/.claude/settings.json`).
/// Optionally merges Claude Code's piped stdin JSON (model, context_window %, session cost)
/// with PULSARBAR's live Claude 5h & Weekly quota percentages and reset countdown.
pub fn claude_statusline_output(
    board: &Dashboard,
    stdin_json: Option<&str>,
    v: &View,
    now: Time,
) -> String {
    let mut parts: Vec<String> = Vec::new();
    if let Some(raw) = stdin_json.filter(|s| !s.trim().is_empty())
        && let Ok(val) = serde_json::from_str::<serde_json::Value>(raw)
    {
        if let Some(model) = val["model"]["display_name"]
            .as_str()
            .or_else(|| val["model"]["id"].as_str())
        {
            let clean_model = crate::data::clean(model);
            if !clean_model.is_empty() {
                parts.push(clean_model);
            }
        }
        if let Some(ctx) = val["context_window"]["used_percentage"]
            .as_f64()
            .filter(|n| n.is_finite() && (0.0..=100.0).contains(n))
        {
            parts.push(format!("ctx {:.0}%", ctx));
        }
        if let Some(cost) = val["cost"]["total_cost_usd"]
            .as_f64()
            .filter(|n| n.is_finite() && *n > 0.0 && *n < 100_000.0)
        {
            parts.push(format!("${cost:.2}"));
        }
    }

    let suffix = if v.left { " left" } else { "" };
    if let Some(claude) = board
        .accounts
        .iter()
        .find(|a| a.reading.provider == Provider::Claude && !a.reading.limits.is_empty())
    {
        let r = &claude.reading;
        let session = r.limits.iter().find(|w| {
            let l = w.name.to_ascii_lowercase();
            l.contains("5-hour") || l.contains("5h") || l.contains("session")
        });
        let weekly = r
            .limits
            .iter()
            .filter(|w| {
                let l = w.name.to_ascii_lowercase();
                l.contains("weekly") && !l.contains("fable")
            })
            .max_by(|a, b| a.used.total_cmp(&b.used))
            .or_else(|| {
                r.limits
                    .iter()
                    .max_by(|a, b| a.used.total_cmp(&b.used))
            });

        let mut quota_bits = Vec::new();
        let mut worst_used = 0.0f64;
        if let Some(s) = session {
            worst_used = worst_used.max(s.used);
            let reset = s
                .reset
                .filter(|t| *t > now)
                .map(|t| format!(" ({})", duration((t - now).num_seconds())))
                .unwrap_or_default();
            quota_bits.push(format!("5h {}{suffix}{reset}", percent(s.percent(v.left))));
        }
        if let Some(w) = weekly
            && session.is_none_or(|s| s.name != w.name)
        {
            worst_used = worst_used.max(w.used);
            let reset = w
                .reset
                .filter(|t| *t > now)
                .map(|t| format!(" ({})", duration((t - now).num_seconds())))
                .unwrap_or_default();
            quota_bits.push(format!("7d {}{suffix}{reset}", percent(w.percent(v.left))));
        }
        if !quota_bits.is_empty() {
            let icon = if worst_used >= 90.0 {
                "▲"
            } else if worst_used >= 75.0 {
                "◉"
            } else {
                "◈"
            };
            parts.push(format!("{icon} {}", quota_bits.join(" · ")));
        }
    } else {
        let s = summarize_status_bar(board, v, now);
        if let Some(pct) = s.display_pct {
            parts.push(format!(
                "{} {} {}{suffix}",
                s.icon,
                provider_short_code(&s.provider),
                percent(pct)
            ));
        }
    }

    if parts.is_empty() {
        "○ PULSARBAR\n".into()
    } else {
        format!("{}\n", parts.join(" │ "))
    }
}

/// Evaluates peak quota against warn/crit thresholds.
/// Returns `(exit_code, single_line_message)` with 0=OK, 1=WARN, 2=CRIT, 3=NO DATA.
pub fn check_status(board: &Dashboard, v: &View, now: Time, warn_at: u8, crit_at: u8) -> (u8, String) {
    let s = summarize_status_bar(board, v, now);
    let Some(peak) = s.peak_used else {
        return (3, "UNKNOWN: no quota readings available\n".into());
    };
    let crit = f64::from(crit_at.max(warn_at));
    let warn = f64::from(warn_at);
    let shown = percent(if v.left { (100.0 - peak).clamp(0.0, 100.0) } else { peak });
    let mode = if v.left { "left" } else { "used" };
    let code = if peak >= crit {
        2
    } else if peak >= warn {
        1
    } else {
        0
    };
    let state = match code {
        2 => "CRITICAL",
        1 => "WARNING",
        _ => "OK",
    };
    let heading = if s
        .window
        .to_ascii_lowercase()
        .starts_with(&s.provider.to_ascii_lowercase())
    {
        s.window
    } else {
        format!("{} · {}", s.provider, s.window)
    };
    (code, format!("{state}: {heading} ({shown} {mode})\n"))
}

struct RankedProvider {
    headroom: f64,
    reset_ts: i64,
    id: &'static str,
    name: String,
    used: f64,
    window: String,
    reset: Option<Time>,
}

fn collect_ranked_providers(board: &Dashboard, now: Time) -> Vec<RankedProvider> {
    let has_fresh = board.accounts.iter().any(|a| !a.reading.stale(now));
    let mut ranked: Vec<RankedProvider> = Vec::new();
    for a in &board.accounts {
        let r = &a.reading;
        if r.limits.is_empty() || (has_fresh && r.stale(now)) {
            continue;
        }
        let live: Vec<&crate::data::Limit> = r
            .limits
            .iter()
            .filter(|w| w.reset.is_none_or(|t| t > now))
            .collect();
        let active: Vec<&crate::data::Limit> = if live.is_empty() {
            r.limits.iter().collect()
        } else {
            live
        };
        let pool: Vec<&crate::data::Limit> = if r.provider == Provider::Gemini {
            let g: Vec<&crate::data::Limit> = active
                .iter()
                .copied()
                .filter(|w| w.name.to_ascii_lowercase().contains("gemini"))
                .collect();
            if g.is_empty() { active } else { g }
        } else {
            active
        };
        let Some(tightest) = pool.into_iter().max_by(|x, y| x.used.total_cmp(&y.used)) else {
            continue;
        };
        let headroom = (100.0 - tightest.used).clamp(0.0, 100.0);
        let reset_ts = tightest.reset.map(|d| d.timestamp()).unwrap_or(i64::MAX);
        ranked.push(RankedProvider {
            headroom,
            reset_ts,
            id: r.provider.id(),
            name: r.provider.name().to_string(),
            used: tightest.used,
            window: tightest.name.clone(),
            reset: tightest.reset,
        });
    }
    ranked.sort_by(|a, b| {
        b.headroom
            .total_cmp(&a.headroom)
            .then_with(|| a.reset_ts.cmp(&b.reset_ts))
    });
    ranked
}

pub fn best_provider_output(board: &Dashboard, as_json: bool) -> (u8, String) {
    let ranked = collect_ranked_providers(board, chrono::Utc::now());
    let Some(top) = ranked.first() else {
        return (
            3,
            if as_json {
                "{\"recommended\":null,\"ranked\":[]}\n".into()
            } else {
                String::new()
            },
        );
    };
    if as_json {
        let items: Vec<serde_json::Value> = ranked
            .iter()
            .map(|p| {
                serde_json::json!({
                    "provider": p.id,
                    "providerName": p.name,
                    "headroomPercent": (p.headroom * 10.0).round() / 10.0,
                    "peakUsedPercent": (p.used * 10.0).round() / 10.0,
                    "tightestWindow": p.window,
                    "resetsAt": p.reset.map(|d| d.to_rfc3339()),
                })
            })
            .collect();
        let obj = serde_json::json!({
            "recommended": items.first().cloned(),
            "ranked": items,
        });
        (0, format!("{obj}\n"))
    } else {
        (0, format!("{}\n", top.id))
    }
}

fn md_escape(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_control())
        .map(|c| if c == '|' { '·' } else { c })
        .collect()
}

pub fn weekly_digest_markdown(board: &Dashboard, weeks: usize, now: Time) -> String {
    let date_label = now.format("%b %-d, %Y");
    let mut lines = vec![
        format!("# PULSARBAR Weekly Digest ({date_label})"),
        String::new(),
        format!("- **Window**: Last {weeks} calendar weeks (Monday – Sunday)"),
        format!("- **Connected accounts**: {}", board.accounts.len()),
        String::new(),
        format!("## Provider Pressure ({weeks}W)"),
        "| Provider | Peak | Average | Weeks | AMP Spend |".into(),
        "| :--- | ---: | ---: | ---: | ---: |".into(),
    ];
    for a in &board.accounts {
        let recent: Vec<&crate::data::Week> = a.weeks.values().rev().take(weeks).collect();
        let peaks: Vec<f64> = recent
            .iter()
            .filter_map(|w| w.peaks.values().copied().reduce(f64::max))
            .collect();
        let peak = peaks
            .iter()
            .copied()
            .reduce(f64::max)
            .map(percent)
            .unwrap_or_else(|| "—".into());
        let avg = if peaks.is_empty() {
            "—".into()
        } else {
            percent(peaks.iter().sum::<f64>() / peaks.len() as f64)
        };
        let amp: f64 = recent.iter().filter_map(|w| w.cost).sum();
        let amp_str = if amp > 0.0 {
            format!("${amp:.2}")
        } else {
            "—".into()
        };
        lines.push(format!(
            "| {} | {peak} | {avg} | {} | {amp_str} |",
            md_escape(&a.reading.title()),
            peaks.len().max(recent.iter().filter(|w| w.cost.is_some()).count())
        ));
    }
    if let Some(ref agents) = board.local_agents
        && agents.has_activity()
    {
        let cache = agents
            .cache_hit_percent_7d()
            .map(|c| format!(" · {}% cache", c.round() as u64))
            .unwrap_or_default();
        lines.push(String::new());
        lines.push("## Local Coding Agents (7d)".into());
        lines.push(format!(
            "- **Combined**: {} sessions · {} tokens{cache} · ~${:.2} API equiv.",
            agents.sessions_7d(),
            fmt_tokens(agents.tokens_7d()),
            agents.estimated_api_usd_7d()
        ));
    }
    lines.join("\n") + "\n"
}

struct UpcomingResetRow {
    slug: String,
    provider_id: &'static str,
    provider_name: &'static str,
    kind: &'static str,
    title: String,
    detail: String,
    at: Time,
}

fn collect_upcoming_resets(board: &Dashboard, now: Time) -> Vec<UpcomingResetRow> {
    let mut rows = Vec::new();
    for (acct_idx, a) in board.accounts.iter().enumerate() {
        let r = &a.reading;
        for (win_idx, w) in r.limits.iter().enumerate() {
            if let Some(reset) = w.reset
                && reset > now
            {
                let lower = w.name.to_ascii_lowercase();
                let kind = if lower.contains("5-hour") || lower.contains("5h") || lower.contains("session") {
                    "sessionReset"
                } else {
                    "weeklyReset"
                };
                rows.push(UpcomingResetRow {
                    slug: format!("win-{}-{acct_idx}-{win_idx}-{}", r.provider.id(), reset.timestamp()),
                    provider_id: r.provider.id(),
                    provider_name: r.provider.name(),
                    kind,
                    title: format!("{} · {}", r.title(), w.name),
                    detail: format!("{} used", percent(w.used)),
                    at: reset,
                });
            }
        }
        for (mr_idx, mr) in r.resets.iter().enumerate() {
            if let Some(exp) = mr.expires
                && exp > now
            {
                rows.push(UpcomingResetRow {
                    slug: format!("mreset-{}-{acct_idx}-{mr_idx}-{}", r.provider.id(), exp.timestamp()),
                    provider_id: r.provider.id(),
                    provider_name: r.provider.name(),
                    kind: "manualResetExpiry",
                    title: format!("{} · {} expires", r.title(), mr.name),
                    detail: "Unused manual reset voucher".into(),
                    at: exp,
                });
            }
        }
    }
    rows.sort_by_key(|e| e.at);
    rows
}

pub fn upcoming_resets_report(board: &Dashboard, now: Time, absolute: bool, as_json: bool) -> String {
    let rows = collect_upcoming_resets(board, now);
    if as_json {
        let events: Vec<serde_json::Value> = rows
            .iter()
            .map(|e| {
                serde_json::json!({
                    "provider": e.provider_id,
                    "providerName": e.provider_name,
                    "kind": e.kind,
                    "title": e.title,
                    "detail": e.detail,
                    "date": e.at.to_rfc3339(),
                })
            })
            .collect();
        return format!(
            "{}\n",
            serde_json::json!({
                "generatedAt": now.to_rfc3339(),
                "count": events.len(),
                "events": events,
            })
        );
    }
    if rows.is_empty() {
        return "PULSARBAR · Upcoming Resets\n  No upcoming resets or expiring vouchers found.\n"
            .into();
    }
    let mut out = String::from("PULSARBAR · Upcoming Resets & Vouchers\n\n");
    for e in rows {
        let when_str = until(e.at, now, absolute);
        let badge = match e.kind {
            "sessionReset" => "5H RESET ",
            "manualResetExpiry" => "VOUCHER  ",
            _ => "WEEKLY   ",
        };
        out.push_str(&format!(
            "  {badge} {:<14} {:<36} {}\n",
            when_str,
            fit(&e.title, 36).trim_end(),
            e.detail
        ));
    }
    out
}

/// RFC 5545 calendar export with strictly sanitized ASCII UIDs (zero account UUIDs, CRLF-injection safe).
pub fn upcoming_resets_ics(board: &Dashboard, now: Time) -> String {
    let rows = collect_upcoming_resets(board, now);
    let stamp = now.format("%Y%m%dT%H%M%SZ").to_string();
    let esc = |s: &str| -> String {
        let mut out = String::with_capacity(s.len());
        for ch in s.chars() {
            match ch {
                '\\' => out.push_str("\\\\"),
                ';' => out.push_str("\\;"),
                ',' => out.push_str("\\,"),
                '\n' => out.push_str("\\n"),
                '\r' => {}
                c if c.is_control() => {}
                c => out.push(c),
            }
        }
        out
    };
    let safe_uid = |s: &str| -> String {
        s.chars()
            .filter(|c| c.is_ascii_alphanumeric() || matches!(*c, '-' | '_'))
            .take(64)
            .collect()
    };
    let mut lines = vec![
        "BEGIN:VCALENDAR".to_string(),
        "VERSION:2.0".to_string(),
        "PRODID:-//PULSARBAR//Reset & Renewal Timeline//EN".to_string(),
        "CALSCALE:GREGORIAN".to_string(),
        "METHOD:PUBLISH".to_string(),
    ];
    for e in rows {
        let start = e.at.format("%Y%m%dT%H%M%SZ").to_string();
        let end = (e.at + Duration::minutes(30))
            .format("%Y%m%dT%H%M%SZ")
            .to_string();
        lines.push("BEGIN:VEVENT".into());
        lines.push(format!("UID:{}@pulsarbar.local", safe_uid(&e.slug)));
        lines.push(format!("DTSTAMP:{stamp}"));
        lines.push(format!("DTSTART:{start}"));
        lines.push(format!("DTEND:{end}"));
        lines.push(format!("SUMMARY:{}", esc(&format!("PULSARBAR: {}", e.title))));
        lines.push(format!("DESCRIPTION:{}", esc(&e.detail)));
        if e.kind == "manualResetExpiry" {
            lines.push("BEGIN:VALARM".into());
            lines.push("TRIGGER:-P1D".into());
            lines.push("ACTION:DISPLAY".into());
            lines.push(format!("DESCRIPTION:{}", esc(&e.title)));
            lines.push("END:VALARM".into());
        }
        lines.push("END:VEVENT".into());
    }
    lines.push("END:VCALENDAR".into());
    lines.join("\r\n") + "\r\n"
}

pub fn agents_report(
    analytics: &pulsarbar_providers::codex_local::LocalAgentAnalytics,
    view: crate::source::AgentsView,
    as_json: bool,
) -> String {
    if as_json {
        return format!("{}\n", analytics.to_json(true));
    }
    let cache = analytics
        .cache_hit_percent
        .map(|c| format!(" · {:.0}% cache", c))
        .unwrap_or_default();
    let mut extra_parts = Vec::new();
    if analytics.gemini_cli_tokens > 0 {
        extra_parts.push(format!(" / Gemini {}", fmt_tokens(analytics.gemini_cli_tokens)));
    }
    if analytics.opencode_tokens > 0 {
        extra_parts.push(format!(" / OpenCode {}", fmt_tokens(analytics.opencode_tokens)));
    }
    let mut out = format!(
        "PULSARBAR · Local Coding Agents ({}d · Claude Code + Codex + Gemini CLI + OpenCode)\n",
        analytics.days
    );
    out.push_str(&format!(
        "  Total: {} sessions · {} tokens (Claude {} / Codex {}{}){cache} · ~${:.2} API equiv.\n\n",
        analytics.total_sessions,
        fmt_tokens(analytics.total_tokens),
        fmt_tokens(analytics.claude_tokens),
        fmt_tokens(analytics.codex_tokens),
        extra_parts.join(""),
        analytics.estimated_api_usd,
    ));
    match view {
        crate::source::AgentsView::Daily => {
            if analytics.daily.is_empty() {
                out.push_str("  No local Claude Code or Codex CLI sessions recorded in this window.\n");
            } else {
                out.push_str("  DATE        SESSIONS   CLAUDE     CODEX      TOTAL      CACHE    API EQ.\n");
                out.push_str("  ─────────────────────────────────────────────────────────────────────────\n");
                for d in &analytics.daily {
                    let c = d
                        .cache_hit_percent()
                        .map(|v| format!("{v:>4.0}%"))
                        .unwrap_or_else(|| "   — ".into());
                    out.push_str(&format!(
                        "  {}  {:>8}   {:>8}   {:>8}   {:>8}   {}   ${:>7.2}\n",
                        d.date,
                        d.sessions,
                        fmt_tokens(d.claude_tokens),
                        fmt_tokens(d.codex_tokens),
                        fmt_tokens(d.total_tokens()),
                        c,
                        d.estimated_api_usd,
                    ));
                }
            }
        }
        crate::source::AgentsView::Projects => {
            if analytics.projects.is_empty() {
                out.push_str("  No per-project repository activity recorded in this window.\n");
            } else {
                out.push_str("  PROJECT                    SESSIONS   CLAUDE     CODEX      TOTAL      API EQ.\n");
                out.push_str("  ───────────────────────────────────────────────────────────────────────────────\n");
                for p in &analytics.projects {
                    out.push_str(&format!(
                        "  {}  {:>8}   {:>8}   {:>8}   {:>8}   ${:>7.2}\n",
                        fit(&p.name, 24),
                        p.sessions,
                        fmt_tokens(p.claude_tokens),
                        fmt_tokens(p.codex_tokens),
                        fmt_tokens(p.total_tokens()),
                        p.estimated_api_usd,
                    ));
                }
            }
        }
        crate::source::AgentsView::Models => {
            if analytics.models.is_empty() {
                out.push_str("  No model usage recorded in this window.\n");
            } else {
                out.push_str("  MODEL                      MSGS    INPUT      OUTPUT     CACHE RD   API EQ.\n");
                out.push_str("  ────────────────────────────────────────────────────────────────────────────\n");
                for m in &analytics.models {
                    out.push_str(&format!(
                        "  {}  {:>6}  {:>8}   {:>8}   {:>8}   ${:>7.2}\n",
                        fit(&m.display_name, 24),
                        m.messages,
                        fmt_tokens(m.input_tokens),
                        fmt_tokens(m.output_tokens),
                        fmt_tokens(m.cache_read_tokens),
                        m.estimated_api_usd,
                    ));
                }
            }
        }
    }
    out
}

/// Prometheus / OpenMetrics text exposition format (strict label escaping, zero emails or account IDs).
pub fn prometheus_output(board: &Dashboard, now: Time) -> String {
    fn esc_label(s: &str) -> String {
        let mut out = String::with_capacity(s.len());
        for ch in s.chars() {
            match ch {
                '\\' => out.push_str("\\\\"),
                '"' => out.push_str("\\\""),
                '\n' => out.push_str("\\n"),
                c if c.is_control() => {}
                c => out.push(c),
            }
        }
        out
    }

    let mut out = String::new();
    out.push_str("# HELP pulsarbar_limit_used_percent Current reported quota usage percentage (0-100).\n");
    out.push_str("# TYPE pulsarbar_limit_used_percent gauge\n");
    for a in &board.accounts {
        let r = &a.reading;
        let prov = r.provider.id();
        let acct = r.account;
        for w in &r.limits {
            out.push_str(&format!(
                "pulsarbar_limit_used_percent{{provider=\"{prov}\",account=\"{acct}\",window=\"{}\"}} {:.2}\n",
                esc_label(&w.name),
                w.used.clamp(0.0, 100.0),
            ));
        }
    }

    out.push_str("# HELP pulsarbar_limit_remaining_percent Current remaining quota percentage (0-100).\n");
    out.push_str("# TYPE pulsarbar_limit_remaining_percent gauge\n");
    for a in &board.accounts {
        let r = &a.reading;
        let prov = r.provider.id();
        let acct = r.account;
        for w in &r.limits {
            out.push_str(&format!(
                "pulsarbar_limit_remaining_percent{{provider=\"{prov}\",account=\"{acct}\",window=\"{}\"}} {:.2}\n",
                esc_label(&w.name),
                (100.0 - w.used).clamp(0.0, 100.0),
            ));
        }
    }

    out.push_str("# HELP pulsarbar_limit_reset_timestamp_seconds Unix epoch seconds when the quota window resets.\n");
    out.push_str("# TYPE pulsarbar_limit_reset_timestamp_seconds gauge\n");
    for a in &board.accounts {
        let r = &a.reading;
        let prov = r.provider.id();
        let acct = r.account;
        for w in &r.limits {
            if let Some(reset) = w.reset {
                out.push_str(&format!(
                    "pulsarbar_limit_reset_timestamp_seconds{{provider=\"{prov}\",account=\"{acct}\",window=\"{}\"}} {}\n",
                    esc_label(&w.name),
                    reset.timestamp(),
                ));
            }
        }
    }

    let ranked = collect_ranked_providers(board, now);
    if !ranked.is_empty() {
        out.push_str("# HELP pulsarbar_best_headroom_percent Remaining quota headroom percent per provider.\n");
        out.push_str("# TYPE pulsarbar_best_headroom_percent gauge\n");
        for item in &ranked {
            out.push_str(&format!(
                "pulsarbar_best_headroom_percent{{provider=\"{}\"}} {:.2}\n",
                item.id,
                item.headroom.clamp(0.0, 100.0),
            ));
        }
    }

    if let Some(ref agents) = board.local_agents
        && agents.has_activity()
    {
        out.push_str("# HELP pulsarbar_local_agent_tokens_7d Trailing 7-day local coding agent tokens.\n");
        out.push_str("# TYPE pulsarbar_local_agent_tokens_7d gauge\n");
        let pairs: [(&str, u64, usize); 4] = [
            (
                "claude_code",
                agents.claude_code.as_ref().map_or(0, |c| c.last_7d.total_tokens()),
                agents.claude_code.as_ref().map_or(0, |c| c.last_7d.sessions),
            ),
            (
                "codex",
                agents.codex.as_ref().map_or(0, |c| c.last_7d.total_tokens()),
                agents.codex.as_ref().map_or(0, |c| c.last_7d.sessions),
            ),
            (
                "gemini_cli",
                agents.gemini_cli.as_ref().map_or(0, |c| c.last_7d.total_tokens()),
                agents.gemini_cli.as_ref().map_or(0, |c| c.last_7d.sessions),
            ),
            (
                "opencode",
                agents.opencode.as_ref().map_or(0, |c| c.last_7d.total_tokens()),
                agents.opencode.as_ref().map_or(0, |c| c.last_7d.sessions),
            ),
        ];
        for (agent, tokens, _) in pairs {
            if tokens > 0 {
                out.push_str(&format!(
                    "pulsarbar_local_agent_tokens_7d{{agent=\"{agent}\"}} {tokens}\n"
                ));
            }
        }
        out.push_str("# HELP pulsarbar_local_agent_sessions_7d Trailing 7-day local coding agent sessions.\n");
        out.push_str("# TYPE pulsarbar_local_agent_sessions_7d gauge\n");
        for (agent, _, sessions) in pairs {
            if sessions > 0 {
                out.push_str(&format!(
                    "pulsarbar_local_agent_sessions_7d{{agent=\"{agent}\"}} {sessions}\n"
                ));
            }
        }
    }

    out.push_str("# HELP pulsarbar_scrape_timestamp_seconds Unix epoch seconds when metrics were emitted.\n");
    out.push_str("# TYPE pulsarbar_scrape_timestamp_seconds gauge\n");
    out.push_str(&format!("pulsarbar_scrape_timestamp_seconds {}\n", now.timestamp()));
    out
}
