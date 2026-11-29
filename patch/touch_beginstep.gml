// Раскладка считается каждый кадр, чтобы пережить смену размера окна/GUI
var gw = display_get_gui_width();
var gh = display_get_gui_height();
var u = gh / 480;
tc_u = u;
// отступы от выреза / полоски «домой» (считаются ниже, в блоке iOS; здесь — с прошлого кадра)
var safe_l = tc_safe_l();
var safe_r = tc_safe_r();
var safe_b = tc_safe_b();
tc_jr = 62 * u;
tc_jx = tc_jr + 28 * u + safe_l;
tc_jy = gh - tc_jr - 28 * u - safe_b;
tc_br = 30 * u;
// Z снизу, X левее, C сверху
tc_bx = [gw - 52 * u - safe_r, gw - 116 * u - safe_r, gw - 52 * u - safe_r];
tc_by = [gh - 62 * u - safe_b, gh - 124 * u - safe_b, gh - 186 * u - safe_b];
tcl_apply_layout(gw, gh);  // сохранённое расположение (touch_layout.gml)
// Какие клавиши жмут три кнопки («Настройки порта» → «Кнопки»)
var keychoices = tcl_key_choices();
for (var mb = 0; mb < 3; mb++)
{
    tc_keys[4 + mb] = keychoices[global.tcl_map[mb]][0];
    tc_names[mb] = keychoices[global.tcl_map[mb]][1];
}
tc_ready = true;

// Курсор-тачпад обрабатываем первым: занятые им касания джойстик и кнопки не берут
tc_mouse_step(u, gw, gh);
tc_mic_step(u, gw, gh);
tcx_step(u, gw, gh);  // кнопка скриншота, ответы на экспорт/импорт, заряд (touch_extras.gml)
tcdbg_step();         // режим отладки для наблюдения с ПК (touch_debug.gml)

// На iOS кнопки Z/X/C обрабатывает нативный код (arch.mm): он видит касания сразу, мимо кадров игры,
// и пишет их в «сырую» клавиатуру движка. Ему нужна раскладка — пишем её в файл, только когда она меняется
if (os_type == os_ios)
{
    // Перевод «сырых» координат касания движка (пиксели вида) в GUI: gui = a * raw + b по каждой оси.
    // Сверяем по настоящим касаниям: где движок видит палец (raw) и где он в GUI. Берём крайние точки —
    // так перевод точно совпадает с игрой при любой рамке/масштабе. Пока касаний мало — оценка по рамке
    var ww = window_get_width();
    var wh = window_get_height();
    if (!variable_global_exists("tc_cal") || global.tc_cal_w != ww || global.tc_cal_h != wh)
    {
        global.tc_cal = [-1, 0, -1, 0, -1, 0, -1, 0];
        global.tc_cal_w = ww;
        global.tc_cal_h = wh;
    }
    var cal = global.tc_cal;
    for (var ci = 0; ci < 10; ci++)
    {
        if (!device_mouse_check_button(ci, mb_left))
            continue;
        var crx = device_mouse_raw_x(ci);
        var cry = device_mouse_raw_y(ci);
        var cgx = device_mouse_x_to_gui(ci);
        var cgy = device_mouse_y_to_gui(ci);
        if (cal[0] < 0 || crx < cal[0]) { cal[0] = crx; cal[1] = cgx; }
        if (cal[2] < 0 || crx > cal[2]) { cal[2] = crx; cal[3] = cgx; }
        if (cal[4] < 0 || cry < cal[4]) { cal[4] = cry; cal[5] = cgy; }
        if (cal[6] < 0 || cry > cal[6]) { cal[6] = cry; cal[7] = cgy; }
    }
    global.tc_cal = cal;
    var ap = application_get_position();
    var cax = gw / max(1, ap[2] - ap[0]);
    var cbx = -ap[0] * cax;
    var cay = gh / max(1, ap[3] - ap[1]);
    var cby = -ap[1] * cay;
    if (cal[2] - cal[0] > 40)
    {
        cax = (cal[3] - cal[1]) / (cal[2] - cal[0]);
        cbx = cal[1] - cax * cal[0];
    }
    if (cal[6] - cal[4] > 40)
    {
        cay = (cal[7] - cal[5]) / (cal[6] - cal[4]);
        cby = cal[5] - cay * cal[4];
    }

    // Безопасная зона из arch.mm (доли экрана) -> отступы в GUI. Если игра и так не заходит под вырез
    // (рамки по бокам), отступ получается 0
    if (!variable_global_exists("tc_safe_timer") || --global.tc_safe_timer <= 0)
    {
        global.tc_safe_timer = 30;
        if (file_exists("idelta_safearea.txt"))
        {
            var sf = file_text_open_read("idelta_safearea.txt");
            if (sf >= 0)
            {
                var fl = file_text_read_real(sf);
                var ft = file_text_read_real(sf);
                var fr = file_text_read_real(sf);
                var fb = file_text_read_real(sf);
                file_text_close(sf);
                var sl = max(0, cax * (fl * ww) + cbx);
                var sr = max(0, gw - (cax * (ww - fr * ww) + cbx));
                var sb = max(0, gh - (cay * (wh - fb * wh) + cby));
                global.tc_safe = [min(sl, gw / 4), min(sr, gw / 4), min(sb, gh / 4)];
            }
        }
    }

    var nat = "0";
    if (!tcl_controls_hidden() && !global.tcl_menu && !global.tcl_edit)
    {
        nat = "1 " + string_format(cax, 0, 5) + " " + string_format(cbx, 0, 2) + " " + string_format(cay, 0, 5) + " " + string_format(cby, 0, 2);
        for (var nb = 0; nb < 3; nb++)
            nat += " " + string(round(tc_bx[nb])) + " " + string(round(tc_by[nb])) + " " + string(round(tc_brs[nb] * 1.35));
        // джойстик/крестовина: центр, радиус, режим (0 — джойстик, 1 — стрелочки)
        nat += " " + string(round(tc_jx)) + " " + string(round(tc_jy)) + " " + string(round(tc_jr)) + " " + (tcl_dpad_mode() ? "1" : "0");
        // коды клавиш трёх кнопок (переназначение)
        nat += " " + string(tc_keys[4]) + " " + string(tc_keys[5]) + " " + string(tc_keys[6]);
    }
    if (!variable_global_exists("tc_native_sig") || global.tc_native_sig != nat)
    {
        global.tc_native_sig = nat;
        ios_write_file("idelta_buttons.txt", nat);
    }
}

// Меню управления / правка расположения / кнопки скрыты: сенсорные клавиши отпущены
if (tcl_step(u, gw, gh))
{
    tc_joy = -1;
    tc_jdx = 0;
    tc_jdy = 0;
    var none = array_create(7, false);
    var rel = array_create(7, false);
    for (var r = 0; r < 7; r++)
        rel[r] = tc_held[r];
    global.tc_keys = tc_keys;
    global.tc_down = none;
    global.tc_pressed = array_create(7, false);
    global.tc_released = rel;
    tc_held = none;
    return;
}

var nh = array_create(7, false);
var dp_used = array_create(10, false);  // касания, которые забрала крестовина

if (tcl_dpad_mode())
{
    // Стрелочки вместо джойстика: крестовина на месте джойстика. Любое касание в её квадрате
    // жмёт стрелку по направлению от центра; в углу между стрелками — сразу две (диагональ)
    tc_joy = -1;
    tc_jdx = 0;
    tc_jdy = 0;
    for (var di = 0; di < 10; di++)
    {
        if (!device_mouse_check_button(di, mb_left) || tc_mouse_owns(di))
            continue;
        var ddx = device_mouse_x_to_gui(di) - tc_jx;
        var ddy = device_mouse_y_to_gui(di) - tc_jy;
        if (abs(ddx) > tc_jr * 1.15 || abs(ddy) > tc_jr * 1.15)
            continue;
        dp_used[di] = true;
        var dlen = point_distance(0, 0, ddx, ddy);
        if (dlen < tc_jr * 0.18)
            continue;
        var dnx = ddx / dlen;
        var dny = ddy / dlen;
        if (dny < -0.38) nh[0] = true;
        if (dny > 0.38) nh[1] = true;
        if (dnx < -0.38) nh[2] = true;
        if (dnx > 0.38) nh[3] = true;
    }
}
else
{
// Джойстик держит одно касание, начатое рядом с ним
if (tc_joy >= 0 && !device_mouse_check_button(tc_joy, mb_left))
    tc_joy = -1;
if (tc_joy < 0)
{
    for (var i = 0; i < 10; i++)
    {
        if (device_mouse_check_button_pressed(i, mb_left) && !tc_mouse_owns(i)
            && point_distance(device_mouse_x_to_gui(i), device_mouse_y_to_gui(i), tc_jx, tc_jy) < tc_jr * 1.6)
        {
            tc_joy = i;
            break;
        }
    }
}

tc_jdx = 0;
tc_jdy = 0;
if (tc_joy >= 0)
{
    var dx = device_mouse_x_to_gui(tc_joy) - tc_jx;
    var dy = device_mouse_y_to_gui(tc_joy) - tc_jy;
    var len = point_distance(0, 0, dx, dy);
    if (len > tc_jr * 0.3)
    {
        // 0.38 ~ sin(22.5): восемь секторов, по диагонали зажаты две стрелки
        var nx = dx / len;
        var ny = dy / len;
        nh[0] = ny < -0.38;
        nh[1] = ny > 0.38;
        nh[2] = nx < -0.38;
        nh[3] = nx > 0.38;
    }
    var lim = min(len, tc_jr);
    if (len > 0)
    {
        tc_jdx = dx / len * lim;
        tc_jdy = dy / len * lim;
    }
}
}

// Кнопки: любое касание, кроме джойстикового; можно скользить пальцем между ними
for (var j = 0; j < 10; j++)
{
    if (j == tc_joy || dp_used[j] || !device_mouse_check_button(j, mb_left) || tc_mouse_owns(j))
        continue;
    var tx = device_mouse_x_to_gui(j);
    var ty = device_mouse_y_to_gui(j);
    for (var b = 0; b < 3; b++)
    {
        if (point_distance(tx, ty, tc_bx[b], tc_by[b]) < tc_brs[b] * 1.35)
            nh[4 + b] = true;
    }
    // Касание между двумя соседними кнопками (Z+X, X+C) нажимает обе — удобно одним пальцем
    for (var p = 0; p < 2; p++)
    {
        var mx = (tc_bx[p] + tc_bx[p + 1]) / 2;
        var my = (tc_by[p] + tc_by[p + 1]) / 2;
        if (point_distance(tx, ty, mx, my) < min(tc_brs[p], tc_brs[p + 1]) * 0.75)
        {
            nh[4 + p] = true;
            nh[5 + p] = true;
        }
    }
}

// Быстрые тапы: игра идёт 30 кадров/с, и касание, начатое и законченное между кадрами, по одному
// «зажато ли сейчас» теряется. Поэтому смотрим и само событие касания за кадр
var tap = array_create(7, false);
for (var tj = 0; tj < 10; tj++)
{
    if (!device_mouse_check_button_pressed(tj, mb_left) || dp_used[tj] || tj == tc_joy || tc_mouse_owns(tj))
        continue;
    var ttx = device_mouse_x_to_gui(tj);
    var tty = device_mouse_y_to_gui(tj);
    for (var tb = 0; tb < 3; tb++)
    {
        if (point_distance(ttx, tty, tc_bx[tb], tc_by[tb]) < tc_brs[tb] * 1.35)
            tap[4 + tb] = true;
    }
}

// Состояние сенсорных кнопок для tc_keyboard_check* (на них перенаправлены проверки клавиш во всей игре).
// keyboard_key_press не годится: iOS-движок сбрасывает такие нажатия каждый кадр, и удержание не работает
var pressed = array_create(7, false);
var released = array_create(7, false);
for (var k = 0; k < 7; k++)
{
    if (tap[k])
        nh[k] = true;  // короткий тап держим нажатым хотя бы этот кадр
    // новое касание засчитывается нажатием, даже если кнопка была зажата в прошлом кадре
    pressed[k] = (nh[k] && !tc_held[k]) || tap[k];
    released[k] = !nh[k] && tc_held[k];
}
global.tc_keys = tc_keys;
global.tc_down = nh;
global.tc_pressed = pressed;
global.tc_released = released;
tc_held = nh;
