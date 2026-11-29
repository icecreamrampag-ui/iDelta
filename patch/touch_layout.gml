// Настройка сенсорного управления: шестерёнка в левом верхнем углу -> меню
//   «Скрыть кнопки» / «Показать кнопки» — джойстик, Z/X/C и панель нажатий не рисуются и не ловят касания
//   «Расположение» — перетаскивание джойстика и кнопок пальцем, «Готово» / «Сбросить»
// Положения хранятся в долях экрана (tc_layout.txt), чтобы не съезжать на другом разрешении.
// Элементы: 0 — джойстик, 1 — Z, 2 — X, 3 — C

function tcl_init()
{
    if (variable_global_exists("tcl_ready"))
        return;
    global.tcl_ready = true;
    global.tcl_hidden = false;
    global.tcl_menu = false;
    global.tcl_edit = false;
    global.tcl_pos = [[-1, -1], [-1, -1], [-1, -1], [-1, -1]];
    global.tcl_scale = [1, 1, 1, 1];  // свой размер у джойстика, Z, X, C
    global.tcl_dpad = false;          // стрелочки вместо джойстика
    global.tcl_gamepad = true;        // игра видит геймпад
    global.tcl_alpha = 1;             // видимость кнопок (множитель прозрачности, 0.25–2.5)
    global.tcl_alpha_touch = -1;
    global.tcl_relaunch = false;      // смена главы: false — обычная (открыть приложение самому), true — авто (джейлбрейк/TrollStore)
    global.tcl_pad_timer = 0;
    global.tcl_pad_present = false;
    global.tcl_page = 0;              // страница меню: 0 — основная, 1 — «Ещё функции»
    global.tcl_haptics = false;       // вибрация при нажатии (touch_extras.gml, arch.mm)
    global.tcl_fps = false;           // счётчик FPS и заряда
    global.tcl_shot = false;          // кнопка скриншота
    global.tcl_stick_sens = 1;        // чувствительность курсора от стика геймпада (0.25–3)
    global.tcl_tp_sens = 1;           // чувствительность тачпада DualSense (0.25–3)
    global.tcl_style = 0;             // вид кнопок: 0 — пиксели, 1 — пиксели цветные, 2 — гладкие, 3 — контур (touch_style.gml)
    global.tcl_map = [0, 1, 2];       // какие клавиши жмут три кнопки (индексы в tcl_key_choices)
    global.tcl_pause = false;         // пауза при сворачивании (arch.mm, touch_extras.gml)
    global.tcl_key_esc = false;       // доп. кнопки слева под шестерёнкой (touch_extras.gml)
    global.tcl_key_enter = false;
    global.tcl_key_f1 = true;         // F1 — только в главе 2 (бой со Спамтоном NEO)
    global.tcl_sel = -1;        // выделенный в режиме правки элемент (для ползунка размера)
    global.tcl_slider_touch = -1;
    global.tcl_drag = -1;        // какой элемент тащим
    global.tcl_drag_touch = -1;
    global.tcl_drag_dx = 0;
    global.tcl_drag_dy = 0;
    if (!file_exists("tc_layout.txt"))
        return;
    var f = file_text_open_read("tc_layout.txt");
    if (f < 0)
        return;
    global.tcl_hidden = file_text_read_real(f) > 0;
    file_text_readln(f);
    for (var e = 0; e < 4; e++)
    {
        var fx = file_text_read_real(f);
        file_text_readln(f);
        var fy = file_text_read_real(f);
        file_text_readln(f);
        global.tcl_pos[e] = [fx, fy];
    }
    for (var e = 0; e < 4 && !file_text_eof(f); e++)
    {
        var sc = file_text_read_real(f);
        file_text_readln(f);
        if (sc > 0)
            global.tcl_scale[e] = clamp(sc, 0.5, 2);
    }
    if (!file_text_eof(f))
    {
        global.tcl_dpad = file_text_read_real(f) > 0;
        file_text_readln(f);
    }
    if (!file_text_eof(f))
    {
        global.tcl_gamepad = file_text_read_real(f) > 0;
        file_text_readln(f);
    }
    if (!file_text_eof(f))
    {
        var al = file_text_read_real(f);
        file_text_readln(f);
        if (al > 0)
            global.tcl_alpha = clamp(al, 0.25, 2.5);
    }
    if (!file_text_eof(f))
    {
        global.tcl_relaunch = file_text_read_real(f) > 0;
        file_text_readln(f);
    }
    if (!file_text_eof(f))
    {
        global.tcl_haptics = file_text_read_real(f) > 0;
        file_text_readln(f);
    }
    if (!file_text_eof(f))
    {
        global.tcl_fps = file_text_read_real(f) > 0;
        file_text_readln(f);
    }
    if (!file_text_eof(f))
    {
        global.tcl_shot = file_text_read_real(f) > 0;
        file_text_readln(f);
    }
    if (!file_text_eof(f))
    {
        var ss = file_text_read_real(f);
        file_text_readln(f);
        if (ss > 0)
            global.tcl_stick_sens = clamp(ss, 0.25, 3);
    }
    if (!file_text_eof(f))
    {
        var ts = file_text_read_real(f);
        file_text_readln(f);
        if (ts > 0)
            global.tcl_tp_sens = clamp(ts, 0.25, 3);
    }
    var flags = [global.tcl_pause, global.tcl_key_esc, global.tcl_key_enter, global.tcl_key_f1];
    for (var fl = 0; fl < 4 && !file_text_eof(f); fl++)
    {
        flags[fl] = file_text_read_real(f) > 0;
        file_text_readln(f);
    }
    global.tcl_pause = flags[0];
    global.tcl_key_esc = flags[1];
    global.tcl_key_enter = flags[2];
    global.tcl_key_f1 = flags[3];
    if (!file_text_eof(f))
    {
        global.tcl_style = clamp(round(file_text_read_real(f)), 0, 3);
        file_text_readln(f);
    }
    var nkeys = array_length(tcl_key_choices());
    for (var mk = 0; mk < 3 && !file_text_eof(f); mk++)
    {
        global.tcl_map[mk] = clamp(round(file_text_read_real(f)), 0, nkeys - 1);
        file_text_readln(f);
    }
    file_text_close(f);
    tcl_write_relaunch();
}

// Нативная часть (arch.mm) читает этот файл в момент смены главы
function tcl_write_relaunch()
{
    if (os_type != os_ios)
        return;
    ios_write_file("idelta_relaunch.txt", global.tcl_relaunch ? "1" : "0");
    ios_write_file("idelta_haptics.txt", global.tcl_haptics ? "1" : "0");
    ios_write_file("idelta_pause.txt", global.tcl_pause ? "1" : "0");
    // курсор с тачпада/стика геймпада: "вкл чувствительность_стика чувствительность_тачпада"
    ios_write_file("idelta_gamepad.txt", (global.tcl_gamepad ? "1 " : "0 ") + string_format(global.tcl_stick_sens, 0, 2) + " " + string_format(global.tcl_tp_sens, 0, 2));
}

function tcl_save()
{
    var f = file_text_open_write("tc_layout.txt");
    if (f < 0)
        return;
    file_text_write_real(f, global.tcl_hidden ? 1 : 0);
    file_text_writeln(f);
    for (var e = 0; e < 4; e++)
    {
        file_text_write_real(f, global.tcl_pos[e][0]);
        file_text_writeln(f);
        file_text_write_real(f, global.tcl_pos[e][1]);
        file_text_writeln(f);
    }
    for (var e = 0; e < 4; e++)
    {
        file_text_write_real(f, global.tcl_scale[e]);
        file_text_writeln(f);
    }
    file_text_write_real(f, global.tcl_dpad ? 1 : 0);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_gamepad ? 1 : 0);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_alpha);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_relaunch ? 1 : 0);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_haptics ? 1 : 0);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_fps ? 1 : 0);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_shot ? 1 : 0);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_stick_sens);
    file_text_writeln(f);
    file_text_write_real(f, global.tcl_tp_sens);
    file_text_writeln(f);
    var flags = [global.tcl_pause, global.tcl_key_esc, global.tcl_key_enter, global.tcl_key_f1];
    for (var fl = 0; fl < 4; fl++)
    {
        file_text_write_real(f, flags[fl] ? 1 : 0);
        file_text_writeln(f);
    }
    file_text_write_real(f, global.tcl_style);
    file_text_writeln(f);
    for (var mk = 0; mk < 3; mk++)
    {
        file_text_write_real(f, global.tcl_map[mk]);
        file_text_writeln(f);
    }
    file_text_close(f);
    tcl_write_relaunch();
}

// Прозрачность элемента управления с учётом настройки «Видимость кнопок»
function tca(a)
{
    tcl_init();
    return min(1, a * global.tcl_alpha);
}

function tcl_dpad_mode()
{
    tcl_init();
    return global.tcl_dpad;
}

function tcl_controls_hidden()
{
    tcl_init();
    return (global.tcl_hidden || tc_gamepad_present()) && !global.tcl_edit;
}

// Вызывается в контексте obj_gamecontroller после расчёта раскладки по умолчанию: подменяет
// tc_jx/tc_jy и tc_bx/tc_by сохранёнными положениями
function tcl_apply_layout(gw, gh)
{
    tcl_init();
    tc_jr *= global.tcl_scale[0];
    tc_brs = [tc_br * global.tcl_scale[1], tc_br * global.tcl_scale[2], tc_br * global.tcl_scale[3]];
    var p = global.tcl_pos[0];
    if (p[0] >= 0)
    {
        tc_jx = p[0] * gw;
        tc_jy = p[1] * gh;
    }
    for (var b = 0; b < 3; b++)
    {
        p = global.tcl_pos[b + 1];
        if (p[0] >= 0)
        {
            tc_bx[b] = p[0] * gw;
            tc_by[b] = p[1] * gh;
        }
    }
    // Увеличенные элементы не должны вылезать за край экрана и под вырез / полоску «домой»
    var sl = tc_safe_l();
    var sr = tc_safe_r();
    var sb = tc_safe_b();
    tc_jx = clamp(tc_jx, tc_jr + sl, gw - tc_jr - sr);
    tc_jy = clamp(tc_jy, tc_jr, gh - tc_jr - sb);
    for (var b = 0; b < 3; b++)
    {
        tc_bx[b] = clamp(tc_bx[b], tc_brs[b] + sl, gw - tc_brs[b] - sr);
        tc_by[b] = clamp(tc_by[b], tc_brs[b], gh - tc_brs[b] - sb);
    }
}

// Отступы безопасной зоны в GUI (вычисляет touch_beginstep.gml по данным arch.mm); на ПК — 0
function tc_safe_l()
{
    return variable_global_exists("tc_safe") ? global.tc_safe[0] : 0;
}

function tc_safe_r()
{
    return variable_global_exists("tc_safe") ? global.tc_safe[1] : 0;
}

function tc_safe_b()
{
    return variable_global_exists("tc_safe") ? global.tc_safe[2] : 0;
}

function tcl_layout(u, gw, gh)
{
    var L = {};
    L.gear_x = 30 * u + tc_safe_l();
    L.gear_y = 30 * u;
    L.gear_r = 18 * u;
    L.w = 400 * u;
    L.h = 440 * u;
    L.l = gw / 2 - L.w / 2;
    L.t = gh / 2 - L.h / 2;
    L.bw = 330 * u;
    L.bh = 36 * u;
    L.b1_y = L.t + 60 * u;
    L.b2_y = L.t + 102 * u;
    L.b3_y = L.t + 144 * u;
    L.b5_y = L.t + 186 * u;   // геймпад вкл/выкл
    L.b6_y = L.t + 228 * u;   // смена главы: обычная / авто
    L.al_y = L.t + 284 * u;   // «Кнопки ›» (на странице «Кнопки» — ползунок «Видимость кнопок»)
    L.al_l = gw / 2 - 130 * u;
    L.al_r = gw / 2 + 130 * u;
    L.b7_y = L.t + 356 * u;   // «Ещё функции…»
    L.b4_y = L.t + 404 * u;   // закрыть
    L.done_x = gw / 2 - 80 * u;
    L.reset_x = gw / 2 + 80 * u;
    L.top_y = 36 * u;
    L.top_w = 140 * u;
    L.top_h = 40 * u;
    L.sz_y = L.top_y + 74 * u;      // ползунок размера выделенного элемента
    L.sz_l = gw / 2 - 160 * u;
    L.sz_r = gw / 2 + 160 * u;
    return L;
}

function tcl_in_button(tx, ty, cx, cy, w, h)
{
    return point_in_rectangle(tx, ty, cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2);
}

// true — управление сейчас не должно ловить касания (меню, правка, скрыто)
function tcl_step(u, gw, gh)
{
    tcl_init();
    var L = tcl_layout(u, gw, gh);

    if (global.tcl_drag_touch >= 0 && !device_mouse_check_button(global.tcl_drag_touch, mb_left))
    {
        global.tcl_drag_touch = -1;
        global.tcl_drag = -1;
    }
    if (global.tcl_slider_touch >= 0 && !device_mouse_check_button(global.tcl_slider_touch, mb_left))
        global.tcl_slider_touch = -1;
    if (global.tcl_alpha_touch >= 0 && !device_mouse_check_button(global.tcl_alpha_touch, mb_left))
    {
        global.tcl_alpha_touch = -1;
        tcl_save();
    }

    for (var i = 0; i < 10; i++)
    {
        if (!device_mouse_check_button_pressed(i, mb_left) || global.tcm_owned[i])
            continue;
        var tx = device_mouse_x_to_gui(i);
        var ty = device_mouse_y_to_gui(i);

        if (global.tcl_edit)
        {
            global.tcm_owned[i] = true;
            if (tcl_in_button(tx, ty, L.done_x, L.top_y, L.top_w, L.top_h))
            {
                global.tcl_edit = false;
                tcl_save();
                continue;
            }
            if (tcl_in_button(tx, ty, L.reset_x, L.top_y, L.top_w, L.top_h))
            {
                global.tcl_pos = [[-1, -1], [-1, -1], [-1, -1], [-1, -1]];
                global.tcl_scale = [1, 1, 1, 1];
                tcl_save();
                continue;
            }
            if (global.tcl_sel >= 0 && abs(ty - L.sz_y) < 24 * u && tx > L.sz_l - 30 * u && tx < L.sz_r + 30 * u)
            {
                global.tcl_slider_touch = i;
                continue;
            }
            // какой элемент ближе всего к пальцу
            var ex = [tc_jx, tc_bx[0], tc_bx[1], tc_bx[2]];
            var ey = [tc_jy, tc_by[0], tc_by[1], tc_by[2]];
            var er = [tc_jr, tc_brs[0], tc_brs[1], tc_brs[2]];
            var best = -1;
            var bestd = 100000;
            for (var e = 0; e < 4; e++)
            {
                var d = point_distance(tx, ty, ex[e], ey[e]);
                if (d < er[e] * 1.4 && d < bestd)
                {
                    best = e;
                    bestd = d;
                }
            }
            if (best >= 0)
            {
                global.tcl_sel = best;
                global.tcl_drag = best;
                global.tcl_drag_touch = i;
                global.tcl_drag_dx = ex[best] - tx;
                global.tcl_drag_dy = ey[best] - ty;
            }
            continue;
        }

        if (global.tcl_menu && global.tcl_page == 4)
        {
            global.tcm_owned[i] = true;
            if (!point_in_rectangle(tx, ty, L.l, L.t, L.l + L.w, L.t + L.h))
            {
                global.tcl_menu = false;
                global.tcl_page = 0;
            }
            else
                tcl_buttons_tap(i, tx, ty, L, gw, u);
            continue;
        }

        if (global.tcl_menu && global.tcl_page == 3)
        {
            global.tcm_owned[i] = true;
            if (!point_in_rectangle(tx, ty, L.l, L.t, L.l + L.w, L.t + L.h))
            {
                global.tcl_menu = false;
                global.tcl_page = 0;
            }
            else
                tcx_keys_tap(tx, ty, L, gw);  // touch_extras.gml
            continue;
        }

        if (global.tcl_menu && global.tcl_page == 2)
        {
            global.tcm_owned[i] = true;
            if (!point_in_rectangle(tx, ty, L.l, L.t, L.l + L.w, L.t + L.h))
            {
                global.tcl_menu = false;
                global.tcl_page = 0;
            }
            else
                tcx_pad_tap(i, tx, ty, L, gw, u);  // touch_extras.gml
            continue;
        }

        if (global.tcl_menu && global.tcl_page == 1)
        {
            global.tcm_owned[i] = true;
            if (!point_in_rectangle(tx, ty, L.l, L.t, L.l + L.w, L.t + L.h))
            {
                global.tcl_menu = false;
                global.tcl_page = 0;
            }
            else
                tcx_menu_tap(tx, ty, L, gw);  // touch_extras.gml
            continue;
        }

        if (global.tcl_menu)
        {
            global.tcm_owned[i] = true;
            if (tcl_in_button(tx, ty, gw / 2, L.b7_y, L.bw, L.bh))
                global.tcl_page = 1;
            else if (tcl_in_button(tx, ty, gw / 2, L.b1_y, L.bw, L.bh))
            {
                global.tcl_hidden = !global.tcl_hidden;
                tcl_save();
            }
            else if (tcl_in_button(tx, ty, gw / 2, L.b2_y, L.bw, L.bh))
            {
                global.tcl_menu = false;
                global.tcl_edit = true;
            }
            else if (tcl_in_button(tx, ty, gw / 2, L.b3_y, L.bw, L.bh))
            {
                global.tcl_dpad = !global.tcl_dpad;
                tcl_save();
            }
            else if (tcl_in_button(tx, ty, gw / 2, L.b5_y, L.bw, L.bh))
                global.tcl_page = 2;  // «Настройки геймпада»
            else if (tcl_in_button(tx, ty, gw / 2, L.b6_y, L.bw, L.bh))
            {
                // язык: авто -> русский -> английский -> авто; применяется после перезапуска
                var lc = tcl_lang_pending();
                ios_write_file("idelta_lang.txt", (lc == "auto") ? "ru" : ((lc == "ru") ? "en" : "auto"));
                global.tcl_lang_changed = true;
            }
            else if (tcl_in_button(tx, ty, gw / 2, L.al_y, L.bw, L.bh))
                global.tcl_page = 4;  // «Кнопки»: назначение, стиль, видимость
            else if (tcl_in_button(tx, ty, gw / 2, L.b4_y, L.bw, L.bh) || !point_in_rectangle(tx, ty, L.l, L.t, L.l + L.w, L.t + L.h))
                global.tcl_menu = false;
            continue;
        }

        if (point_distance(tx, ty, L.gear_x, L.gear_y) < L.gear_r * 1.5)
        {
            global.tcl_menu = true;
            global.tcm_owned[i] = true;
        }
    }

    if (global.tcl_drag_touch >= 0)
    {
        global.tcm_owned[global.tcl_drag_touch] = true;
        var nx = clamp(device_mouse_x_to_gui(global.tcl_drag_touch) + global.tcl_drag_dx, 0, gw);
        var ny = clamp(device_mouse_y_to_gui(global.tcl_drag_touch) + global.tcl_drag_dy, 0, gh);
        global.tcl_pos[global.tcl_drag] = [nx / gw, ny / gh];
        tcl_apply_layout(gw, gh);
    }

    if (global.tcl_slider_touch >= 0 && global.tcl_sel >= 0)
    {
        global.tcm_owned[global.tcl_slider_touch] = true;
        var st = clamp((device_mouse_x_to_gui(global.tcl_slider_touch) - L.sz_l) / (L.sz_r - L.sz_l), 0, 1);
        global.tcl_scale[global.tcl_sel] = lerp(0.5, 2, st);
    }

    tcx_pad_drag(L, gw);  // ползунки «Настроек геймпада»

    if (global.tcl_alpha_touch >= 0)
    {
        global.tcm_owned[global.tcl_alpha_touch] = true;
        var at = clamp((device_mouse_x_to_gui(global.tcl_alpha_touch) - L.al_l) / (L.al_r - L.al_l), 0, 1);
        global.tcl_alpha = lerp(0.25, 2.5, at);
    }

    return global.tcl_menu || global.tcl_edit || tcl_controls_hidden();
}

function tcl_draw(u, gw, gh)
{
    tcl_init();
    var L = tcl_layout(u, gw, gh);
    var ru_font = tc_mouse_font();
    var ru = ru_font >= 0;
    draw_set_font(ru ? ru_font : -1);
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);
    draw_set_colour(c_white);

    // Шестерёнка: круг с зубцами
    if (!global.tcl_edit)
    {
        tcd_disc(L.gear_x, L.gear_y, L.gear_r * 1.35, global.tcl_menu, c_white, u);
        draw_set_colour(c_white);
        draw_set_alpha(global.tcl_hidden ? 0.35 : 0.75);
        draw_circle(L.gear_x, L.gear_y, L.gear_r * 0.6, true);
        for (var a = 0; a < 360; a += 45)
            draw_line_width(L.gear_x + lengthdir_x(L.gear_r * 0.6, a), L.gear_y + lengthdir_y(L.gear_r * 0.6, a),
                            L.gear_x + lengthdir_x(L.gear_r, a), L.gear_y + lengthdir_y(L.gear_r, a), 3 * u);
    }

    if (global.tcl_edit)
    {
        // рамки вокруг перетаскиваемых элементов
        draw_set_alpha(0.8);
        draw_set_alpha(global.tcl_sel == 0 ? 1 : 0.5);
        draw_circle(tc_jx, tc_jy, tc_jr + 6 * u, true);
        for (var b = 0; b < 3; b++)
        {
            draw_set_alpha(global.tcl_sel == b + 1 ? 1 : 0.5);
            draw_circle(tc_bx[b], tc_by[b], tc_brs[b] + 6 * u, true);
        }
        var tops = ru ? ["Готово", "Сбросить"] : ["Done", "Reset"];
        var txs = [L.done_x, L.reset_x];
        for (var k = 0; k < 2; k++)
        {
            draw_set_alpha(0.6);
            draw_set_colour(c_black);
            draw_roundrect_ext(txs[k] - L.top_w / 2, L.top_y - L.top_h / 2, txs[k] + L.top_w / 2, L.top_y + L.top_h / 2, 10 * u, 10 * u, false);
            draw_set_colour(c_white);
            draw_set_alpha(1);
            draw_text_transformed(txs[k], L.top_y, tops[k], u * 0.75, u * 0.75, 0);
        }
        draw_set_alpha(0.7);
        draw_set_alpha(0.7);
        if (global.tcl_sel < 0)
            draw_text_transformed(gw / 2, L.top_y + 40 * u, ru ? "Перетаскивайте джойстик и кнопки. Нажмите на элемент, чтобы менять размер" : "Drag the joystick and buttons. Tap one to resize it", u * 0.55, u * 0.55, 0);
        else
        {
            var el = ru ? [global.tcl_dpad ? "Стрелки" : "Джойстик", "Z", "X", "C"] : [global.tcl_dpad ? "Arrows" : "Joystick", "Z", "X", "C"];
            draw_text_transformed(gw / 2, L.top_y + 44 * u, (ru ? "Размер: " : "Size: ") + el[global.tcl_sel] + " " + string_format(global.tcl_scale[global.tcl_sel], 1, 1) + "x", u * 0.65, u * 0.65, 0);
            draw_set_alpha(0.4);
            draw_line_width(L.sz_l, L.sz_y, L.sz_r, L.sz_y, 4 * u);
            draw_set_alpha(1);
            draw_circle(lerp(L.sz_l, L.sz_r, (global.tcl_scale[global.tcl_sel] - 0.5) / 1.5), L.sz_y, 12 * u, false);
        }
        return;
    }

    if (!global.tcl_menu)
        return;
    draw_set_colour(c_black);
    draw_set_alpha(0.85);
    draw_roundrect_ext(L.l, L.t, L.l + L.w, L.t + L.h, 16 * u, 16 * u, false);
    draw_set_colour(c_white);
    draw_set_alpha(1);
    draw_roundrect_ext(L.l, L.t, L.l + L.w, L.t + L.h, 16 * u, 16 * u, true);
    if (global.tcl_page == 4)
    {
        draw_text_transformed(gw / 2, L.t + 28 * u, ru ? "Кнопки" : "Buttons", u, u, 0);
        tcl_buttons_draw(u, gw, L, ru);
        return;
    }
    if (global.tcl_page == 3)
    {
        draw_text_transformed(gw / 2, L.t + 28 * u, ru ? "Доп. кнопки" : "Extra buttons", u, u, 0);
        tcx_keys_draw(u, gw, L, ru);  // touch_extras.gml
        return;
    }
    if (global.tcl_page == 2)
    {
        draw_text_transformed(gw / 2, L.t + 28 * u, ru ? "Настройки геймпада" : "Gamepad settings", u, u, 0);
        tcx_pad_draw(u, gw, L, ru);  // touch_extras.gml
        return;
    }
    if (global.tcl_page == 1)
    {
        draw_text_transformed(gw / 2, L.t + 28 * u, ru ? "Ещё функции" : "More features", u, u, 0);
        tcx_menu_draw(u, gw, L, ru);  // touch_extras.gml
        return;
    }
    draw_text_transformed(gw / 2, L.t + 28 * u, ru ? "Настройки порта" : "Port settings", u, u, 0);
    var pad =global.tcl_gamepad ? (tc_gamepad_present() ? (ru ? "вкл (подключён)" : "on (connected)") : (ru ? "вкл" : "on")) : (ru ? "выкл" : "off");
    var labels = ru
        ? [global.tcl_hidden ? "Показать кнопки" : "Скрыть кнопки", "Расположение", global.tcl_dpad ? "Джойстик вместо стрелочек" : "Стрелочки вместо джойстика", "Геймпад: " + pad + "  ›",
           tcl_lang_label(true), "Ещё функции…", "Закрыть"]
        : [global.tcl_hidden ? "Show buttons" : "Hide buttons", "Layout", global.tcl_dpad ? "Joystick instead of arrows" : "Arrows instead of joystick", "Gamepad: " + pad + "  >",
           tcl_lang_label(false), "More features...", "Close"];
    var ys = [L.b1_y, L.b2_y, L.b3_y, L.b5_y, L.b6_y, L.b7_y, L.b4_y];

    tcx_row(u, gw, gw / 2, L.al_y, L.bw, L.bh, ru ? "Кнопки: назначение, вид  ›" : "Buttons: keys, style  >");
    if (variable_global_exists("tcl_lang_changed") && global.tcl_lang_changed)
    {
        draw_set_alpha(0.9);
        draw_text_transformed(gw / 2, L.al_y + 30 * u, ru ? "Язык сменится после перезапуска приложения" : "Language changes after restarting the app", u * 0.5, u * 0.5, 0);
    }
    else if (tc_gamepad_present())
    {
        draw_set_alpha(0.6);
        draw_text_transformed(gw / 2, L.al_y + 30 * u, ru ? "Геймпад подключён — экранные кнопки скрыты" : "Gamepad connected - on-screen buttons hidden", u * 0.5, u * 0.5, 0);
    }

    for (var k = 0; k < 7; k++)
    {
        draw_set_alpha(0.25);
        draw_roundrect_ext(gw / 2 - L.bw / 2, ys[k] - L.bh / 2, gw / 2 + L.bw / 2, ys[k] + L.bh / 2, 10 * u, 10 * u, false);
        draw_set_alpha(1);
        draw_text_transformed(gw / 2, ys[k], labels[k], u * 0.65, u * 0.65, 0);
    }
}

// Выбор языка, который применится при следующем запуске (idelta_lang.txt): "auto", "ru" или "en"
function tcl_lang_pending()
{
    return ios_lang_choice();
}

function tcl_lang_label(ru)
{
    var c = tcl_lang_pending();
    if (c == "ru")
        return ru ? "Язык: Русский" : "Language: Russian";
    if (c == "en")
        return ru ? "Язык: English" : "Language: English";
    var dev_ru = ios_lang_device_ru();
    return ru ? "Язык: авто (" + (dev_ru ? "Русский" : "English") + ")" : "Language: auto (" + (dev_ru ? "Russian" : "English") + ")";
}
// ---- Страница «Кнопки»: назначение клавиш трём кнопкам, вид, видимость ----
// b1–b3 — кнопки 1–3 (по умолчанию Z, X, C), b5 — стиль, ползунок видимости — b6/al_y, назад — b4

function tcl_key_choices()
{
    return [[ord("Z"), "Z"], [ord("X"), "X"], [ord("C"), "C"], [vk_enter, "Enter"], [vk_shift, "Shift"],
            [vk_control, "Ctrl"], [vk_space, "Space"], [vk_escape, "Esc"]];
}

function tcl_style_name(st, ru)
{
    var n = ru ? ["Пиксели", "Пиксели цветные", "Гладкие", "Контур"] : ["Pixel", "Pixel colored", "Smooth", "Outline"];
    return n[st];
}

function tcl_buttons_tap(i, tx, ty, L, gw, u)
{
    var rows = [L.b1_y, L.b2_y, L.b3_y];
    var n = array_length(tcl_key_choices());
    for (var k = 0; k < 3; k++)
    {
        if (tcl_in_button(tx, ty, gw / 2, rows[k], L.bw, L.bh))
        {
            global.tcl_map[k] = (global.tcl_map[k] + 1) mod n;
            tcl_save();
            return;
        }
    }
    if (tcl_in_button(tx, ty, gw / 2, L.b5_y, L.bw, L.bh))
    {
        global.tcl_style = (global.tcl_style + 1) mod 4;
        tcl_save();
    }
    else if (abs(ty - (L.al_y - 12 * u)) < 26 * u && tx > L.al_l - 30 * u && tx < L.al_r + 30 * u)
        global.tcl_alpha_touch = i;
    else if (tcl_in_button(tx, ty, gw / 2, L.b7_y, L.bw, L.bh))
    {
        global.tcl_map = [0, 1, 2];
        tcl_save();
    }
    else if (tcl_in_button(tx, ty, gw / 2, L.b4_y, L.bw, L.bh))
        global.tcl_page = 0;
}

function tcl_buttons_draw(u, gw, L, ru)
{
    var kc = tcl_key_choices();
    var rows = [L.b1_y, L.b2_y, L.b3_y];
    for (var k = 0; k < 3; k++)
        tcx_row(u, gw, gw / 2, rows[k], L.bw, L.bh, (ru ? "Кнопка " : "Button ") + string(k + 1) + ": " + kc[global.tcl_map[k]][1]);
    tcx_row(u, gw, gw / 2, L.b5_y, L.bw, L.bh, (ru ? "Вид: " : "Style: ") + tcl_style_name(global.tcl_style, ru));
    tcx_row(u, gw, gw / 2, L.b7_y, L.bw, L.bh, ru ? "Сбросить на Z, X, C" : "Reset to Z, X, C");
    tcx_row(u, gw, gw / 2, L.b4_y, L.bw, L.bh, ru ? "Назад" : "Back");

    // Видимость кнопок: ползунок и живой образец кнопки справа
    var sy = L.al_y - 12 * u;
    draw_set_colour(c_white);
    draw_set_alpha(0.8);
    draw_text_transformed(gw / 2, sy - 22 * u, (ru ? "Видимость кнопок: " : "Button visibility: ") + string(round(global.tcl_alpha * 100)) + "%", u * 0.6, u * 0.6, 0);
    draw_set_alpha(0.4);
    draw_line_width(L.al_l, sy + 6 * u, L.al_r, sy + 6 * u, 4 * u);
    draw_set_alpha(1);
    draw_circle(lerp(L.al_l, L.al_r, (global.tcl_alpha - 0.25) / 2.25), sy + 6 * u, 12 * u, false);
    var fnt = asset_get_index("fnt_main");
    var old_font = draw_get_font();
    if (fnt >= 0 && font_exists(fnt))
        draw_set_font(fnt);
    tcd_button(L.al_r + 42 * u, sy + 6 * u, 20 * u, kc[global.tcl_map[0]][1], false, tcd_colour(0), u);
    draw_set_font(old_font);
    draw_set_colour(c_white);
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);
}