// Внешний вид экранного управления. Стиль — «Настройки порта» → «Кнопки» (global.tcl_style):
//   0 — «Пиксели» (по умолчанию): как интерфейс Deltarune — тёмная заливка, белая пиксельная обводка,
//       нажатая кнопка жёлтая
//   1 — «Пиксели цветные»: то же, но кнопки 1–3 жёлтая, голубая, зелёная
//   2 — «Гладкие»: сглаженные круги (рисуем в большом разрешении и уменьшаем с фильтрацией)
//   3 — «Контур»: гладкая обводка без заливки
// Прозрачность везде через tca() — ползунок «Видимость кнопок»
function tcd_style()
{
    tcl_init();
    // только для проверки на ПК: стиль из переменной окружения IDELTA_STYLE
    if (os_type == os_windows)
    {
        var env = environment_get_variable("IDELTA_STYLE");
        if (env != "")
            return clamp(real(env), 0, 3);
    }
    return global.tcl_style;
}

// Цвет кнопки: 0–2 — кнопки 1–3, остальное (стрелки, служебные) — белый
function tcd_colour(idx)
{
    var st = tcd_style();
    if (st != 1 || idx > 2)
        return c_white;
    var cols = [make_colour_rgb(255, 214, 64), make_colour_rgb(90, 195, 255), make_colour_rgb(100, 230, 130)];
    return cols[idx];
}

// Спрайты-заготовки: сплошной круг и кольцо (толщина ~4% радиуса), 192×192, центр посередине
function tcd_sprites()
{
    if (variable_global_exists("tcd_disc_spr") && sprite_exists(global.tcd_disc_spr) && sprite_exists(global.tcd_ring_spr))
        return true;
    var size = 192;
    var c = size / 2;
    var surf = surface_create(size, size);
    if (!surface_exists(surf))
        return false;
    var old_prec = 48;
    draw_set_circle_precision(64);
    surface_set_target(surf);
    draw_clear_alpha(c_black, 0);
    draw_set_colour(c_white);
    draw_set_alpha(1);
    draw_circle(c, c, c - 2, false);
    surface_reset_target();
    global.tcd_disc_spr = sprite_create_from_surface(surf, 0, 0, size, size, false, false, c, c);
    surface_set_target(surf);
    draw_clear_alpha(c_black, 0);
    draw_circle(c, c, c - 2, false);
    // вырезаем середину: и цвет, и прозрачность -> 0
    gpu_set_blendmode_ext(bm_zero, bm_zero);
    draw_circle(c, c, c - 2 - size * 0.035, false);
    gpu_set_blendmode(bm_normal);
    surface_reset_target();
    global.tcd_ring_spr = sprite_create_from_surface(surf, 0, 0, size, size, false, false, c, c);
    surface_free(surf);
    draw_set_circle_precision(old_prec);
    return true;
}

// Гладкий круг (ring = true — кольцо) радиуса r
function tcd_circle(ox, oy, r, col, alpha, ring)
{
    if (tcd_pixel())
    {
        tcd_pcircle(ox, oy, r, col, alpha, ring);
        return;
    }
    if (!tcd_sprites())
    {
        draw_set_colour(col);
        draw_set_alpha(alpha);
        draw_circle(ox, oy, r, ring);
        return;
    }
    var spr = ring ? global.tcd_ring_spr : global.tcd_disc_spr;
    var s = r / (sprite_get_width(spr) / 2 - 2);
    var filt = gpu_get_texfilter();
    gpu_set_texfilter(true);
    draw_sprite_ext(spr, 0, ox, oy, s, s, 0, col, alpha);
    gpu_set_texfilter(filt);
}

// Круглая кнопка без подписи: лёгкая заливка + тонкая обводка; нажатая — заливка ярче
function tcd_disc(ox, oy, r, on, col, u)
{
    var st = tcd_style();
    tcd_circle(ox, oy + 2 * u, r, c_black, tca(0.18), false);   // мягкая тень
    if (st <= 1)
    {
        // пиксельный: тёмная заливка как у окон Deltarune, нажатая — жёлтая обводка (или ярче свой цвет)
        var ring_col = (on && col == c_white) ? make_colour_rgb(255, 255, 0) : col;
        tcd_circle(ox, oy, r, c_black, tca(on ? 0.6 : 0.42), false);
        if (on)
            tcd_circle(ox, oy, r, ring_col, tca(0.22), false);
        tcd_circle(ox, oy, r, ring_col, tca(on ? 1 : 0.75), true);
        return;
    }
    if (st == 2)
        tcd_circle(ox, oy, r, c_white, tca(on ? 0.32 : 0.1), false);
    else if (on)
        tcd_circle(ox, oy, r, col, tca(0.25), false);
    tcd_circle(ox, oy, r, col, tca(on ? 0.95 : 0.55), true);
}

function tcd_label(ox, oy, text, scale, col, on)
{
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);
    draw_set_colour(c_black);
    draw_set_alpha(tca(0.35));
    draw_text_transformed(ox + scale * 0.6, oy + scale * 0.6, text, scale, scale, 0);
    draw_set_colour(col);
    draw_set_alpha(tca(on ? 1 : 0.85));
    draw_text_transformed(ox, oy, text, scale, scale, 0);
}

function tcd_button(ox, oy, r, text, on, col, u)
{
    tcd_disc(ox, oy, r, on, col, u);
    // длинные подписи (Enter, Shift, Space) — мельче, чтобы влезли
    if (tcd_pixel())
    {
        var p = tcd_px();
        var sc = max(1, round(r / (15 * p))) * p;
        if (string_length(text) > 1)
            sc = max(p / 2, floor(sc / 2));
        tcd_label(round(ox), round(oy), text, sc, (on && col == c_white) ? make_colour_rgb(255, 255, 0) : col, on);
        return;
    }
    var base = 1.35 * u * r / (30 * u);
    var scale = (string_length(text) > 1) ? base * 0.5 : base;
    tcd_label(ox, oy, text, scale, col, on);
}

function tcd_arrow(ox, oy, s, dir)
{
    if (tcd_pixel())
    {
        tcd_parrow(ox, oy, s, dir);
        return;
    }
    switch (dir)
    {
        case 0: draw_triangle(ox, oy - s, ox - s, oy + s * 0.6, ox + s, oy + s * 0.6, false); break;
        case 1: draw_triangle(ox, oy + s, ox - s, oy - s * 0.6, ox + s, oy - s * 0.6, false); break;
        case 2: draw_triangle(ox - s, oy, ox + s * 0.6, oy - s, ox + s * 0.6, oy + s, false); break;
        case 3: draw_triangle(ox + s, oy, ox - s * 0.6, oy - s, ox - s * 0.6, oy + s, false); break;
    }
}

// Джойстик: тонкое кольцо с едва заметной заливкой и «шляпка», которая ходит за пальцем
function tcd_joystick(jx, jy, jr, dx, dy, active, held, u)
{
    tcd_circle(jx, jy, jr, c_white, tca(active ? 0.09 : 0.05), false);
    tcd_circle(jx, jy, jr, c_white, tca(active ? 0.5 : 0.32), true);
    // маленькие стрелки по краям, зажатое направление ярче
    var ax = [0, 0, -1, 1];
    var ay = [-1, 1, 0, 0];
    draw_set_colour(c_white);
    for (var d = 0; d < 4; d++)
    {
        draw_set_alpha(tca(held[d] ? 0.9 : 0.22));
        tcd_arrow(jx + ax[d] * jr * 0.8, jy + ay[d] * jr * 0.8, jr * 0.07, d);
    }
    var kr = jr * 0.4;
    tcd_circle(jx + dx, jy + dy + 2 * u, kr, c_black, tca(0.2), false);
    tcd_circle(jx + dx, jy + dy, kr, c_white, tca(active ? 0.45 : 0.24), false);
    tcd_circle(jx + dx, jy + dy, kr, c_white, tca(active ? 0.9 : 0.6), true);
}

// Крестовина: четыре круглые кнопки со стрелками
function tcd_dpad(jx, jy, jr, held, u)
{
    var da = jr * 0.6;
    var br = jr * 0.36;
    var ax = [0, 0, -1, 1];
    var ay = [-1, 1, 0, 0];
    for (var d = 0; d < 4; d++)
    {
        var bx = jx + ax[d] * da;
        var by = jy + ay[d] * da;
        tcd_disc(bx, by, br, held[d], c_white, u);
        draw_set_colour(c_white);
        draw_set_alpha(tca(held[d] ? 1 : 0.75));
        tcd_arrow(bx, by, br * 0.38, d);
    }
}

// Панель «что зажато» над джойстиком: капсула со значками
function tcd_panel(cx, py, pw, ph, held, names, u)
{
    var cnt = 0;
    for (var k = 0; k < 7; k++)
        if (held[k]) cnt++;
    var px = cx - pw / 2;
    draw_set_colour(c_black);
    draw_set_alpha(tca(cnt > 0 ? 0.4 : 0.18));
    draw_roundrect_ext(px, py, px + pw, py + ph, ph / 2, ph / 2, false);
    draw_set_colour(c_white);
    draw_set_alpha(tca(cnt > 0 ? 0.4 : 0.15));
    draw_roundrect_ext(px, py, px + pw, py + ph, ph / 2, ph / 2, true);
    if (cnt == 0)
        return;
    var slot = 26 * u;
    var ox = cx - (cnt - 1) * slot / 2;
    var oy = py + ph / 2;
    for (var m = 0; m < 7; m++)
    {
        if (!held[m])
            continue;
        if (m < 4)
        {
            draw_set_colour(c_white);
            draw_set_alpha(tca(1));
            tcd_arrow(ox, oy, 7 * u, m);
        }
        else
        {
            var t = names[m - 4];
            tcd_label(ox, oy, t, (string_length(t) > 1 ? 0.6 : 1.1) * u, tcd_colour(m - 4), true);
        }
        ox += slot;
    }
}

// ---- Пиксельный стиль ----

function tcd_pixel()
{
    return tcd_style() <= 1;
}

// Размер «пикселя» интерфейса: как у спрайтов тёмного мира Deltarune (2 пикселя игры)
function tcd_px()
{
    var u = display_get_gui_height() / 480;
    return max(1, round(2 * u));
}

// Спрайт пиксельного круга радиуса R «пикселей» (ring — кольцо толщиной в 1 пиксель), кэшируется
function tcd_pix_sprite(R, ring)
{
    if (!variable_global_exists("tcd_pix") || !ds_exists(global.tcd_pix, ds_type_map))
        global.tcd_pix = ds_map_create();
    var key = (ring ? "r" : "d") + string(R);
    var spr = ds_map_find_value(global.tcd_pix, key);
    if (!is_undefined(spr) && sprite_exists(spr))
        return spr;
    var size = R * 2;
    var surf = surface_create(size, size);
    if (!surface_exists(surf))
        return -1;
    surface_set_target(surf);
    draw_clear_alpha(c_black, 0);
    draw_set_colour(c_white);
    draw_set_alpha(1);
    var r2 = R * R;
    var in2 = (R - 1) * (R - 1);
    for (var j = 0; j < size; j++)
    {
        for (var i = 0; i < size; i++)
        {
            var dx = i + 0.5 - R;
            var dy = j + 0.5 - R;
            var d = dx * dx + dy * dy;
            if (d <= r2 && (!ring || d > in2))
                draw_point(i, j);
        }
    }
    surface_reset_target();
    spr = sprite_create_from_surface(surf, 0, 0, size, size, false, false, R, R);
    surface_free(surf);
    ds_map_set(global.tcd_pix, key, spr);
    return spr;
}

function tcd_pcircle(ox, oy, r, col, alpha, ring)
{
    var p = tcd_px();
    var R = max(2, round(r / p));
    var spr = tcd_pix_sprite(R, ring);
    var sx = round(ox / p) * p;
    var sy = round(oy / p) * p;
    if (spr < 0)
    {
        draw_set_colour(col);
        draw_set_alpha(alpha);
        draw_circle(sx, sy, r, ring);
        return;
    }
    var filt = gpu_get_texfilter();
    gpu_set_texfilter(false);
    draw_sprite_ext(spr, 0, sx, sy, p, p, 0, col, alpha);
    gpu_set_texfilter(filt);
}

// Пиксельная стрелка-треугольник: n рядов, каждый ряд на 2 пикселя шире; цвет и прозрачность — текущие
function tcd_parrow(ox, oy, s, dir)
{
    var p = tcd_px();
    var n = max(3, round(s / p));
    var sx = round(ox / p) * p;
    var sy = round(oy / p) * p;
    for (var row = 0; row < n; row++)
    {
        var half = row;           // ширина ряда: 2 * half + 1 пикселей
        var off = (row - (n - 1) / 2) * p;
        switch (dir)
        {
            case 0: draw_rectangle(sx - half * p - p / 2, sy + off - p / 2, sx + half * p + p / 2 - 1, sy + off + p / 2 - 1, false); break;
            case 1: draw_rectangle(sx - half * p - p / 2, sy - off - p / 2, sx + half * p + p / 2 - 1, sy - off + p / 2 - 1, false); break;
            case 2: draw_rectangle(sx + off - p / 2, sy - half * p - p / 2, sx + off + p / 2 - 1, sy + half * p + p / 2 - 1, false); break;
            case 3: draw_rectangle(sx - off - p / 2, sy - half * p - p / 2, sx - off + p / 2 - 1, sy + half * p + p / 2 - 1, false); break;
        }
    }
}