"""Un vrai accessoire HomeKit (HAP-python) pour le test de bout en bout
du client HAP de BUD : un pont avec une lampe et un volet."""
import signal
import sys

from pyhap.accessory import Accessory, Bridge
from pyhap.accessory_driver import AccessoryDriver
from pyhap.const import CATEGORY_LIGHTBULB, CATEGORY_WINDOW_COVERING

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 51826
CODE = (sys.argv[2] if len(sys.argv) > 2 else "031-45-154").encode()


class Light(Accessory):
    category = CATEGORY_LIGHTBULB

    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        s = self.add_preload_service("Lightbulb")
        self.on = s.configure_char("On", setter_callback=self.set_on)

    def set_on(self, v):
        print("ACCESSOIRE lampe ->", v, flush=True)


class Shade(Accessory):
    category = CATEGORY_WINDOW_COVERING

    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        s = self.add_preload_service("WindowCovering")
        self.cur = s.configure_char("CurrentPosition", value=0)
        self.tgt = s.configure_char("TargetPosition", value=0, setter_callback=self.set_tgt)
        s.configure_char("PositionState", value=2)

    def set_tgt(self, v):
        print("ACCESSOIRE volet ->", v, flush=True)
        self.cur.set_value(v)


driver = AccessoryDriver(port=PORT, pincode=CODE, persist_file="/tmp/bud-hap-test.state")
bridge = Bridge(driver, "Pont Test BUD")
bridge.add_accessory(Light(driver, "Lampe"))
bridge.add_accessory(Shade(driver, "Volet"))
driver.add_accessory(accessory=bridge)
print("ADRESSE", driver.state.address, PORT, flush=True)
signal.signal(signal.SIGTERM, driver.signal_handler)
driver.start()
