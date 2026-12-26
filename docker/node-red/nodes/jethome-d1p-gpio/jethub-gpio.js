'use strict';
const fs = require('fs');

const GPIO = Object.freeze({
  'relay-1': { pin: 542, direction: 'out' },
  'relay-2': { pin: 541, direction: 'out' },
  'relay-3': { pin: 540, direction: 'out' },
  'input-1': { pin: 558, direction: 'in' },
  'input-2': { pin: 557, direction: 'in' },
  'input-3': { pin: 556, direction: 'in' },
  'input-4': { pin: 555, direction: 'in' },
  'fn-button': { pin: 522, direction: 'in' },
  'led-red': { pin: 538, direction: 'out' },
  'led-green': { pin: 539, direction: 'out' }
});

function valuePath(pin) { return `/host/gpio/gpio${pin}/value`; }
function readPin(cfg) {
  const raw = fs.readFileSync(valuePath(cfg.pin), 'utf8').trim();
  // The sysfs value file already applies the chip's active_low setting.
  return raw === '1';
}

module.exports = function(RED) {
  function GPIOIn(config) {
    RED.nodes.createNode(this, config);
    const node = this;
    const cfg = GPIO[config.pin];
    const interval = Math.max(100, Math.min(10000, Number(config.interval) || 250));
    if (!cfg || cfg.direction !== 'in') { node.error('Выберите вход D1+ из списка.'); return; }
    let last;
    let lastSent = 0;
    const poll = () => {
      try {
        const value = readPin(cfg);
        node.status({ fill: value ? 'green' : 'grey', shape: 'dot', text: `${config.pin}: ${value ? '1' : '0'}` });
        if (value !== last || Date.now() - lastSent >= 10000) {
          last = value;
          lastSent = Date.now();
          node.send({ topic: `jethub/d1p/${config.pin}`, payload: value, pin: config.pin });
        }
      } catch (err) { node.status({ fill: 'red', shape: 'ring', text: err.code || 'GPIO error' }); }
    };
    const initial = setTimeout(poll, 500);
    const timer = setInterval(poll, interval);
    node.on('close', () => { clearTimeout(initial); clearInterval(timer); });
  }

  function GPIOOut(config) {
    RED.nodes.createNode(this, config);
    const node = this;
    const cfg = GPIO[config.pin];
    if (!cfg || cfg.direction !== 'out') { node.error('Выберите реле или LED D1+ из списка.'); return; }
    node.on('input', (msg, send, done) => {
      const finish = done || function(err) { if (err) node.error(err, msg); };
      const value = msg.payload;
      if (!(value === true || value === false || value === 1 || value === 0 || value === '1' || value === '0')) {
        finish(new Error('msg.payload должен быть true/false или 1/0')); return;
      }
      try {
        const on = value === true || value === 1 || value === '1';
        // The sysfs value file applies active_low for the STAT LED lines.
        fs.writeFileSync(valuePath(cfg.pin), on ? '1' : '0');
        node.status({ fill: on ? 'green' : 'grey', shape: 'dot', text: `${config.pin}: ${on ? 'ON' : 'OFF'}` });
        finish();
      } catch (err) { node.status({ fill: 'red', shape: 'ring', text: err.code || 'GPIO error' }); finish(err); }
    });
  }

  function OneWireIn(config) {
    RED.nodes.createNode(this, config);
    const node = this;
    const interval = Math.max(1000, Math.min(60000, Number(config.interval) || 10000));
    const poll = () => {
      let found = false;
      try {
        for (const id of fs.readdirSync('/host/w1').filter(x => /^28-/.test(x))) {
          const text = fs.readFileSync(`/host/w1/${id}/w1_slave`, 'utf8');
          if (!/crc=[0-9a-f]{2} YES/i.test(text)) continue;
          const match = text.match(/t=(-?\d+)/);
          if (!match) continue;
          found = true;
          const celsius = Number(match[1]) / 1000;
          node.send({ topic: `jethub/d1p/1wire/${id}/temperature`, payload: celsius, sensor: id, unit: '°C' });
          node.status({ fill: 'green', shape: 'dot', text: `${id}: ${celsius.toFixed(2)} °C` });
        }
        if (!found) node.status({ fill: 'yellow', shape: 'ring', text: '1-Wire: датчик не найден' });
      } catch (err) { node.status({ fill: 'red', shape: 'ring', text: err.code || '1-Wire error' }); }
    };
    const initial = setTimeout(poll, 500);
    const timer = setInterval(poll, interval);
    node.on('close', () => { clearTimeout(initial); clearInterval(timer); });
  }

  RED.nodes.registerType('jethub-gpio-in', GPIOIn);
  RED.nodes.registerType('jethub-gpio-out', GPIOOut);
  RED.nodes.registerType('jethub-1wire-in', OneWireIn);
  RED.httpAdmin.get('/jethub-d1p-gpio/pins', RED.auth.needsPermission('jethub-d1p-gpio.read'), (req, res) => res.json(GPIO));
};
