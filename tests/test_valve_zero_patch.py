"""The valve-zero patch under emulation, in both slots and under both stub flag patterns."""

from __future__ import annotations

import shutil
from pathlib import Path

import pytest
from build_patch import build_patch_set, load_site_specifications
from conftest import REPOSITORY_ROOT
from firmware_map import FirmwareMap
from trvzb.emulator import CALLEE_SAVED_REGISTERS, STACK_TOP, FirmwareEmulator, outcome_for_every_flag_pattern
from trvzb.image import SLOT_A, SLOT_B
from trvzb.ota import OtaFile
from trvzb.symbols import load_symbols
from unicorn.arm_const import UC_ARM_REG_SP

pytestmark = pytest.mark.skipif(shutil.which("arm-none-eabi-as") is None, reason="arm-none-eabi binutils not on PATH")

PATCH_DIRECTORY = REPOSITORY_ROOT / "patches" / "valve-zero"
SITES = {site.name: site.offset for site in load_site_specifications(PATCH_DIRECTORY / "sites.toml")[2]}
SYMBOLS = load_symbols()
VALVE = SYMBOLS.ram_structs["valve"].address
REQUEST, ENABLED, LAST_DAY, SCREEN_DIRECTION = (
    sum(SYMBOLS.field_address(field)) for field in (
        "calibration_schedule.already_pushed", "calibration_schedule.enabled", "calibration_schedule.last_day",
        "settings.screen_direction",
    )
)
CLOCK_READ, DATAPOINT_TYPE, TIMER_START = 0x1DC4, 0x4E94, 0x61DC
LOCAL_TEMPERATURE_GET, BATTERY_IS_LOW = 0x6324, 0xF64
MARGIN_VALUE = LAST_DAY  # the byte the patch reuses
SENTINELS = {"r4": VALVE, "r5": 0x55555555, "r6": 0x66666666, "r7": 0x77777777}
FRAME = 0x20000100
MAIN = 0x4330
CLOSE = 1
MARGIN = 20
TRAVEL = 303


def offset_of(function: str | int) -> int:
    return function if isinstance(function, int) else SYMBOLS.offset(function)


@pytest.fixture(scope="module")
def patch_set(stock_ota_path: Path):
    return build_patch_set(PATCH_DIRECTORY, OtaFile(str(stock_ota_path)), SYMBOLS)


@pytest.fixture(scope="module")
def run(patch_set, stock_slot_a_path: Path, stock_slot_b_path: Path):
    starts = set(FirmwareMap(str(stock_slot_a_path)).functions)
    images = {SLOT_A: stock_slot_a_path.read_bytes(), SLOT_B: stock_slot_b_path.read_bytes()}

    def run_everywhere(function, arguments, allowed, setup, outcome, patched=True, **stubs):
        """The outcome of one call, required to be the same in every slot and flag pattern."""

        def in_slot(slot):
            def scenario(flags):
                emulator = FirmwareEmulator(
                    slot=slot, slot_image=images[slot], function_starts=starts, clobbered_flags=flags,
                    allowed_functions={offset_of(name) for name in (function, *allowed)}, **stubs,
                )
                if patched:
                    emulator.apply_patch_set(patch_set)
                for address, value in setup.items():
                    emulator.write_byte(address, value)
                for name, value in SENTINELS.items():
                    emulator.engine.reg_write(CALLEE_SAVED_REGISTERS[name], value)
                emulator.call_function(offset_of(function), arguments)
                assert {name: emulator.read_register(name) for name in SENTINELS} == SENTINELS
                assert emulator.engine.reg_read(UC_ARM_REG_SP) == STACK_TOP
                return outcome(emulator)

            return outcome_for_every_flag_pattern(scenario)

        outcomes = [in_slot(slot) for slot in (SLOT_A, SLOT_B)]
        assert outcomes[0] == outcomes[1]
        return outcomes[0]

    return run_everywhere


# --- Closing margin -----------------------------------------------------------


def move(run, current: int, target: int, patched: bool = True, travel: int = TRAVEL, margin_value: int = 0):
    setup = {VALVE + 6: target, VALVE + 7: current, VALVE + 8: 1, VALVE + 0x34: travel & 0xFF, VALVE + 0x35: travel >> 8, MARGIN_VALUE: margin_value}
    return run(
        "valve_apply_target", (), ("unsigned_divide",), setup,
        lambda emulator: (
            [call[:2] for call in emulator.calls_to(SYMBOLS.offset("motor_move"))],
            emulator.read_byte(VALVE + 7), emulator.read_byte(VALVE + 4),
        ),
        patched,
    )


@pytest.mark.parametrize("current", [1, 7, 12, 50, 100])
def test_closing_fully_drives_past_the_counted_position(run, current):
    steps = current * TRAVEL * 10 // 1000
    assert move(run, current, 0, patched=False) == ([(CLOSE, steps)], 0, 3)
    assert move(run, current, 0) == ([(CLOSE, steps + MARGIN)], 0, 3)


@pytest.mark.parametrize("margin_value, margin", [(100, 0), (112, 12), (150, 50)])
def test_the_margin_follows_the_written_value(run, margin_value, margin):
    assert move(run, 50, 0, margin_value=margin_value) == ([(CLOSE, 151 + margin)], 0, 3)
    assert move(run, 50, 12, margin_value=margin_value) == move(run, 50, 12, patched=False)


@pytest.mark.parametrize("current, target", [(0, 7), (12, 100), (100, 12), (12, 1)])
def test_every_other_move_is_stock(run, current, target):
    assert move(run, current, target) == move(run, current, target, patched=False)


@pytest.mark.parametrize("current, target, travel", [(0, 0, TRAVEL), (0, 1, 90)])
def test_moves_of_no_length_stay_so(run, current, target, travel):
    assert move(run, current, target, travel=travel)[0] == [(CLOSE, 0)]


@pytest.mark.parametrize("cave_function", [SITES["cave_close"], SITES["cave_request"]])
def test_cave_functions_preserve_their_callers_registers(run, cave_function):
    run(cave_function, (CLOSE, 50), (), {}, lambda emulator: None)


# --- Calibration schedule -------------------------------------------------------


def schedule(run, request=0, enabled=1, valve_state=4, temperature=215, battery_low=0, hour=12, weekday=1, patched=True):
    """(screens pushed, request byte after, timer re-armed)."""

    def set_clock(emulator, arguments):
        for index, value in enumerate((30, 5, hour, weekday, 21)):
            emulator.write_byte(arguments[0] + index, value)

    return run(
        "calibration_schedule_task", (), (), {REQUEST: request, ENABLED: enabled, LAST_DAY: 14},
        lambda emulator: (
            [call[0] for call in emulator.calls_to(SYMBOLS.offset("screen_push"))],
            emulator.read_byte(REQUEST), len(emulator.calls_to(TIMER_START)),
        ),
        patched,
        return_values={
            SYMBOLS.offset("valve_state_get"): valve_state, LOCAL_TEMPERATURE_GET: temperature,
            BATTERY_IS_LOW: battery_low,
        },
        stub_effects={CLOCK_READ: set_clock},
    )


def test_stock_calibrates_on_monday_noon_and_the_patch_does_not(run):
    assert schedule(run, patched=False) == ([3], 1, 1)
    assert schedule(run) == ([], 0, 1)


@pytest.mark.parametrize("hour, weekday", [(12, 1), (3, 4), (0, 7)])
def test_a_request_calibrates_once_at_any_time(run, hour, weekday):
    assert schedule(run, request=3, hour=hour, weekday=weekday) == ([3], 0, 1)


@pytest.mark.parametrize(
    "blocked", [{"valve_state": 0}, {"valve_state": 1}, {"valve_state": 3}, {"temperature": 49}, {"temperature": -20}, {"battery_low": 1}]
)
def test_a_request_is_dropped_when_calibration_is_not_allowed(run, blocked):
    assert schedule(run, request=3, **blocked) == ([], 0, 1)


@pytest.mark.parametrize("valve_state", [0, 4])
def test_a_request_is_dropped_while_the_schedule_is_disabled(run, valve_state):
    """Else the knob that revives a failed valve would be followed by a second calibration."""
    assert schedule(run, request=3, enabled=0, valve_state=valve_state) == ([], 0, 1)


# --- Request over Zigbee ----------------------------------------------------------


@pytest.mark.parametrize(
    "value, direction, request_after, margin_after",
    [
        (0, 0, 0, 115), (1, 2, 0, 115), (2, 2, 0, 115), (3, 2, 3, 115), (99, 2, 0, 115), (100, 2, 0, 100),
        (112, 2, 0, 112), (150, 2, 0, 150), (151, 2, 0, 115), (255, 2, 0, 115),
    ],
)
def test_screen_direction_carries_the_request_and_the_margin(run, value, direction, request_after, margin_after):
    frame = {MARGIN_VALUE: 115} | {FRAME + index: byte for index, byte in enumerate((127, 4, 0, 1, value))}
    direction_after, request, margin, wakes = run(
        "datapoint_command_dispatch", (FRAME,), ("switch8",), frame,
        lambda emulator: (
            emulator.read_byte(SCREEN_DIRECTION), emulator.read_byte(REQUEST), emulator.read_byte(MARGIN_VALUE),
            len(emulator.calls_to(SYMBOLS.offset("display_wake"))),
        ),
        return_values={DATAPOINT_TYPE: 4},
    )
    assert (direction_after, request, margin, wakes) == (direction, request_after, margin_after, 1)


def test_the_reused_bytes_are_zero_after_boot(patch_set, stock_slot_a_path, stock_slot_b_path):
    """So a restart means no pending request and the default margin."""
    for slot, path in ((SLOT_A, stock_slot_a_path), (SLOT_B, stock_slot_b_path)):
        emulator = FirmwareEmulator(slot=slot, slot_image=path.read_bytes(), function_starts=set())
        emulator.apply_patch_set(patch_set)
        emulator.engine.mem_write(REQUEST, b"\xa5" * 4)
        emulator.run_until(SYMBOLS.offset("reset_handler"), MAIN)
        assert emulator.read_bytes(REQUEST, 4) == bytes(4)
