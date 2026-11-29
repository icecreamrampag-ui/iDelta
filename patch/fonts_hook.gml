// Публичный движок падает на встроенных шрифтах Deltarune (у игры особая сборка GameMaker),
// а TTF-шрифты из lang/fonts русификатора рисует нормально. Подменяем встроенные шрифты на TTF.
function tc_font_map(f)
{
    if (!is_numeric(f) || f < 0 || f >= TC_BUILTIN_FONTS)
        return f;
    if (!variable_global_exists("tc_fonts"))
        global.tc_fonts = ds_map_create();
    var cached = ds_map_find_value(global.tc_fonts, f);
    if (!is_undefined(cached))
        return cached;

    var name = font_get_name(f);
    var res = -1;
    // fnt_main_ja -> fnt_main, fnt_8bit_mixed_ja -> fnt_8bit, fnt_legend_alt_ja -> fnt_legend
    var candidates = [name];
    var base = name;
    var suffixes = ["_ja", "_mixed", "_backup", "_alt"];
    for (var s = 0; s < array_length(suffixes); s++)
    {
        base = string_replace(base, suffixes[s], "");
        candidates[array_length(candidates)] = base;
    }
    // Сначала шрифты, которые русификатор уже загрузил сам
    if (variable_global_exists("font_map") && ds_exists(global.font_map, ds_type_map))
    {
        for (var c = 0; c < array_length(candidates) && res < 0; c++)
        {
            var loaded = ds_map_find_value(global.font_map, candidates[c]);
            if (!is_undefined(loaded) && font_exists(loaded) && loaded >= TC_BUILTIN_FONTS)
                res = loaded;
        }
    }
    var dirs = [working_directory + "lang/fonts/", working_directory + "../lang/fonts/"];
    for (var c = 0; c < array_length(candidates) && res < 0; c++)
    {
        for (var d = 0; d < array_length(dirs) && res < 0; d++)
        {
            var path = dirs[d] + candidates[c] + ".ttf";
            if (file_exists(path))
            {
                font_add_enable_aa(false);
                res = font_add(path, font_get_size(f), font_get_bold(f), font_get_italic(f), 32, 1279);
            }
        }
    }
    ds_map_add(global.tc_fonts, f, res);
    return res;
}

function tc_draw_set_font(f)
{
    draw_set_font(tc_font_map(f));
}
