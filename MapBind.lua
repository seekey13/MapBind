addon.name    = 'MapBind';
addon.author  = 'Seekey';
addon.version = '1.0';
addon.desc    = 'Binds M to toggle the in-game map open and closed.';

require('common');
local chat = require('chat');
local ffi  = require('ffi');

--[[
* The key that toggles the map. Anything Ashita's S2D() accepts.
--]]
local KEY = 'M';

local VK_ESCAPE       = 0x1B;
local ESCAPE_SCANCODE = 0x01;
local KEYEVENTF_KEYUP = 0x02;

--[[
* Windows key injection. Ashita's IKeyboard interface can bind keys but cannot
* send them, so closing the map has to go through user32 directly.
--]]
pcall(ffi.cdef, [[
    void __stdcall keybd_event(uint8_t bVk, uint8_t bScan, uint32_t dwFlags, uintptr_t dwExtraInfo);
]]);

local user32;
do
    local ok, mod = pcall(ffi.load, 'user32');
    if (ok) then user32 = mod; end
end

--[[
* Menu name pointer. Same signature used by xivbar, HXUI and thotbar.
* Thanks to Velyn for the original signature.
--]]
local pGameMenu = ashita.memory.find('FFXiMain.dll', 0, '8B480C85C974??8B510885D274??3B05', 16, 0);

--[[
* Returns the name of the menu the game currently has open, or '' for none.
--]]
local function get_menu_name()
    if (pGameMenu == 0) then
        return '';
    end

    local subPointer = ashita.memory.read_uint32(pGameMenu);
    local subValue = ashita.memory.read_uint32(subPointer);
    if (subValue == 0) then
        return '';
    end

    local menuHeader = ashita.memory.read_uint32(subValue + 4);
    local menuName = ashita.memory.read_string(menuHeader + 0x46, 16);
    return string.gsub(tostring(menuName), '\x00', '');
end

--[[
* Reads the map state from the game instead of tracking it locally, so closing
* the map by hand with Escape does not desync the toggle.
*
* If the signature scan ever fails this returns false and the toggle degrades
* to a plain /map, which is the stock behaviour.
--]]
local function is_map_open()
    return string.match(get_menu_name(), 'map') ~= nil;
end

--[[
* True while the game has any text field focused: the chat line, or a bazaar or
* search comment. The low bit of IsInputOpen is the open/closed state.
*
* Ashita's BlockBindsDuringInput setting normally stops keybinds from firing
* while typing, but it can be turned off, so the guard is enforced here too.
--]]
local function is_input_open()
    return bit.band(AshitaCore:GetChatManager():IsInputOpen(), 0x01) ~= 0;
end

--[[
* Frames left before the injected Escape is released. FFXI polls keyboard state
* once per frame, so a key pressed and released inside a single frame is never
* seen. Holding it for a few frames guarantees the poll catches it.
--]]
local escape_frames = 0;

local function close_map()
    if (user32 == nil) then
        return false;
    end

    -- Refuse to start a second press while one is still held, otherwise a held
    -- or spammed key keeps resetting the counter and the release never fires,
    -- leaving Escape stuck down for the whole system.
    if (escape_frames > 0) then
        return false;
    end

    user32.keybd_event(VK_ESCAPE, ESCAPE_SCANCODE, 0, 0);
    escape_frames = 3;
    return true;
end

local function set_bind(enable)
    local kb = AshitaCore:GetInputManager():GetKeyboard();
    local silent = kb:GetSilentBinds();

    kb:SetSilentBinds(true);
    if (enable) then
        -- The 'key' argument marks the keybind as the caller, which is what
        -- gets the typing guard applied. A hand-typed /mapbind never does.
        kb:Bind(kb:S2D(KEY), true, false, false, false, false, false, '/mapbind key');
    else
        kb:Unbind(kb:S2D(KEY), true, false, false, false, false, false);
    end
    kb:SetSilentBinds(silent);
end

--[[
* Ashita consumes a bound key at the keyboard hook, before the command it maps
* to is ever dispatched. So a bound M is swallowed while typing no matter what
* the command handler decides, and the letter never reaches the chat line.
*
* BlockBindsDuringInput is the only switch that stops the bind from firing AND
* lets the keystroke through, so it must be on. It is a global Ashita setting,
* so turning it on is announced rather than done silently.
--]]
local function block_binds_on()
    return AshitaCore:GetInputManager():GetKeyboard():GetBlockBindsDuringInput();
end

local function ensure_block_binds()
    if (block_binds_on()) then
        return;
    end

    AshitaCore:GetInputManager():GetKeyboard():SetBlockBindsDuringInput(true);
    print(chat.header(addon.name) .. chat.warning(string.format(
        'BlockBindsDuringInput was disabled, it has been enabled so %s can be typed in chat.', KEY)));
end

ashita.events.register('load', 'load_cb', function ()
    ensure_block_binds();
    set_bind(true);

    if (pGameMenu == 0) then
        print(chat.header(addon.name) .. chat.error('Menu signature scan failed; M will open the map but not close it.'));
    end
    if (user32 == nil) then
        print(chat.header(addon.name) .. chat.error('Failed to load user32.dll; M will open the map but not close it.'));
    end
end);

ashita.events.register('unload', 'unload_cb', function ()
    set_bind(false);
end);

ashita.events.register('d3d_present', 'present_cb', function ()
    if (escape_frames == 0) then
        return;
    end

    escape_frames = escape_frames - 1;
    if (escape_frames == 0) then
        user32.keybd_event(VK_ESCAPE, ESCAPE_SCANCODE, KEYEVENTF_KEYUP, 0);
    end
end);

ashita.events.register('command', 'command_cb', function (e)
    local args = e.command:args();
    if (#args == 0 or args[1]:lower() ~= '/mapbind') then
        return;
    end

    e.blocked = true;

    local sub = (args[2] ~= nil) and args[2]:lower() or nil;

    -- Diagnostic for when the toggle misbehaves after a client patch.
    if (sub == 'test') then
        print(chat.header(addon.name) .. chat.message(string.format(
            'menu: \'%s\' | map open: %s | input open: %s | block binds: %s | signature: 0x%08X | user32: %s',
            get_menu_name(), tostring(is_map_open()), tostring(is_input_open()),
            tostring(block_binds_on()), pGameMenu, tostring(user32 ~= nil))));
        return;
    end

    -- Checked on every keypress, not only at load, since the setting can be
    -- turned back off at any point in the session.
    if (sub == 'key') then
        ensure_block_binds();
    end

    -- Came from the keybind while a text field is focused, so the keystroke
    -- belongs to whatever the player is typing. Do nothing.
    if (sub == 'key' and is_input_open()) then
        return;
    end

    if (is_map_open()) then
        close_map();
    else
        AshitaCore:GetChatManager():QueueCommand(-1, '/map');
    end
end);
