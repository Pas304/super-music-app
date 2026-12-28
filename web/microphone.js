// Records the room for lib/ui/microphone_web.dart. Rejects without a microphone.
window.openMicrophone = async () => {
  // Made at once: a browser may refuse sound that a tap did not start.
  const context = new AudioContext();
  context.resume();
  let stream;
  try {
    // A phone takes music for noise and removes it, unless told not to.
    stream = await navigator.mediaDevices.getUserMedia({
      audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false },
    });
  } catch (error) {
    context.close();
    throw error;
  }
  const isSafari = navigator.vendor.startsWith('Apple');
  const mimeType = (isSafari
    ? ['audio/mp4;codecs=mp4a.40.2', 'audio/mp4']
    : ['audio/webm;codecs=opus', 'audio/mp4']
  ).find((type) => MediaRecorder.isTypeSupported(type));
  const recorder = new MediaRecorder(stream, { mimeType, audioBitsPerSecond: 128000 });
  const parts = [];
  recorder.addEventListener('dataavailable', (e) => parts.push(e.data));
  recorder.start(500);

  const analyser = context.createAnalyser();
  analyser.fftSize = 1024;
  context.createMediaStreamSource(stream).connect(analyser);
  const latest = new Float32Array(analyser.fftSize);

  // Not in Safari: it does nothing in an app on the home screen of an iPhone, and
  // could take the microphone from the recorder.
  let words = '';
  const speech = !isSafari && window.webkitSpeechRecognition ? new webkitSpeechRecognition() : null;
  if (speech) {
    speech.continuous = speech.interimResults = true;
    speech.onresult = (e) => {
      words = Array.from(e.results, (result) => result[0].transcript).join(' ');
    };
    speech.start();
  }

  return {
    // All since the start, as only the first part says what the format is.
    soFar: async () => {
      if (recorder.state === 'recording') {
        await new Promise((done) => {
          recorder.addEventListener('dataavailable', done, { once: true });
          recorder.requestData();
        });
      }
      return new Uint8Array(await new Blob(parts).arrayBuffer());
    },
    latest: () => {
      analyser.getFloatTimeDomainData(latest);
      return latest;
    },
    words: () => words,
    stop: () => {
      if (recorder.state !== 'inactive') recorder.stop();
      stream.getTracks().forEach((track) => track.stop());
      if (context.state !== 'closed') context.close();
      speech?.abort();
    },
  };
};
