// Hands over the raw sound of the microphone, for microphone.js.
registerProcessor('recorder', class extends AudioWorkletProcessor {
  part = new Float32Array(1024);
  length = 0;
  process([[sound]]) {
    if (sound) {
      this.part.set(sound, this.length);
      this.length += sound.length;
      if (this.length === this.part.length) {
        this.port.postMessage(this.part);
        this.length = 0;
      }
    }
    return true;
  }
});
