// Records the room for lib/ui/microphone_web.dart. Rejects without a microphone.
// Raw sound, as the files that MediaRecorder makes differ between browsers.
window.openMicrophone = async () => {
  // A phone takes music for noise and removes it, unless told not to.
  const stream = await navigator.mediaDevices.getUserMedia({
    audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false },
  });
  // Made after that: an iPhone may change its sample rate for the microphone, and
  // lets a page that records start sound without a tap.
  const context = new AudioContext();
  // A call or another app interrupts it.
  const resume = () => ['running', 'closed'].includes(context.state) || context.resume();
  context.onstatechange = resume;
  let recorder;
  try {
    await context.audioWorklet.addModule('recorder.js');
    recorder = new AudioWorkletNode(context, 'recorder', {
      channelCount: 1,
      channelCountMode: 'explicit',
    });
  } catch (error) {
    stream.getTracks().forEach((track) => track.stop());
    context.close();
    throw error;
  }
  // Silent, but some browsers only run what leads to the speaker.
  context.createMediaStreamSource(stream).connect(recorder).connect(context.destination);
  resume();

  // Not in Safari: it does nothing in an app on the home screen of an iPhone, and
  // could take the microphone from the recorder.
  let words = '';
  const isSafari = navigator.vendor.startsWith('Apple');
  const speech = !isSafari && window.webkitSpeechRecognition ? new webkitSpeechRecognition() : null;
  if (speech) {
    speech.continuous = speech.interimResults = true;
    speech.onresult = (e) => {
      words = Array.from(e.results, (result) => result[0].transcript).join(' ');
    };
    speech.start();
  }

  return {
    rate: context.sampleRate,
    listen: (onSound) => {
      recorder.port.onmessage = (e) => onSound(e.data);
    },
    words: () => words,
    stop: () => {
      recorder.port.onmessage = null;
      stream.getTracks().forEach((track) => track.stop());
      if (context.state !== 'closed') context.close();
      speech?.abort();
    },
  };
};
