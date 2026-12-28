// Zigbee2MQTT external converter: adds the two controls of patches/valve-zero
// to one TRVZB. Both write the screen direction (0xfc11/0x0021, datapoint 127),
// which then reads back 2 whatever was written, so nothing here can be read from
// the valve. A valve whose screen direction was 0 also turns its display.
//
// Set the address below and load it with bridge/request/converter/save. Then
// re-interview the valve and send empty bridge/request/device/options, or
// neither Zigbee2MQTT nor Home Assistant shows the controls.
import * as exposesModule from "zigbee-herdsman-converters/lib/exposes";
import * as sonoffModule from "zigbee-herdsman-converters/devices/sonoff";

const TARGET_IEEE_ADDRESS = "0x0000000000000000";
const SCREEN_DIRECTION = 0x0021;
const UINT8 = 0x20;
// Keep these three, and the default of 20 below, in step with patches/valve-zero/patch.S.
const CALIBRATION_REQUEST = 3;
const MARGIN_VALUE_BASE = 100;
const MAXIMUM_MARGIN_STEPS = 50;

const {presets: e, access: ea} = exposesModule.default ?? exposesModule;
const {definitions} = sonoffModule.default ?? sonoffModule;
const {zigbeeModel, ...stock} = definitions.find((definition) => definition.zigbeeModel?.includes("TRVZB"));

const writeScreenDirection = (entity, value) => entity.write("customSonoffTrvzb", {[SCREEN_DIRECTION]: {value, type: UINT8}});

const valveZero = {
    key: ["valve_calibration", "closing_margin_steps"],
    convertSet: async (entity, key, value) => {
        if (key === "valve_calibration") {
            if (value !== "calibrate") throw new Error(`valve_calibration accepts only "calibrate", got ${value}`);
            await writeScreenDirection(entity, CALIBRATION_REQUEST);
            return;
        }
        const steps = Number(value);
        if (value === "" || value === null || !Number.isInteger(steps) || steps < 0 || steps > MAXIMUM_MARGIN_STEPS) {
            throw new Error(`closing_margin_steps must be a whole number from 0 to ${MAXIMUM_MARGIN_STEPS}, got ${value}`);
        }
        await writeScreenDirection(entity, MARGIN_VALUE_BASE + steps);
        // shortcut: the last value sent, wrong after the valve restarts (back to 20); fix once the patch can report it.
        return {state: {closing_margin_steps: steps}};
    },
};

export default {
    ...stock,
    fingerprint: [{modelID: "TRVZB", ieeeAddr: new RegExp(`^${TARGET_IEEE_ADDRESS}$`)}],
    toZigbee: [...stock.toZigbee, valveZero],
    exposes: [
        ...stock.exposes,
        e.enum("valve_calibration", ea.SET, ["calibrate"]).withDescription("Calibrate the valve travel within about 60 s. Dropped without an error if the valve is out of service, cold or low on battery"),
        e
            .numeric("closing_margin_steps", ea.STATE_SET)
            .withValueMin(0)
            .withValueMax(MAXIMUM_MARGIN_STEPS)
            .withValueStep(1)
            .withUnit("steps")
            .withDescription("Extra motor steps on every move to 0 %. Shows the last value sent; a restart of the valve sets 20 again"),
    ],
};
