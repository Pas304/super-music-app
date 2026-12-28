// Shows a video in YouTube's own player, for lib/ui/video_panel.dart. The page has
// to define `silence`, which stops its other sounds.
let video, videoHost;
window.stopYouTube = () => {
  window.onYouTubeIframeAPIReady = () => {};
  const old = video;
  video = null;
  old?.destroy?.();
  videoHost?.replaceChildren();
};
window.playYouTube = () => video?.playVideo?.();
window.pauseYouTube = () => video?.pauseVideo?.();
window.showYouTube = (host, videoId, onEnd, onPlaying) => {
  stopYouTube();
  silence();
  videoHost = host;
  const show = () => video = new YT.Player(host.appendChild(document.createElement('div')), {
    width: '100%',
    height: '100%',
    videoId,
    playerVars: { autoplay: 1, playsinline: 1 },
    events: {
      onStateChange: (e) => {
        if (e.target !== video) return;
        if (e.data === YT.PlayerState.ENDED) return onEnd(false);
        onPlaying([YT.PlayerState.PLAYING, YT.PlayerState.BUFFERING].includes(e.data));
      },
      onError: (e) => e.target === video && onEnd(true),
    },
  });
  if (window.YT?.Player) return show();
  prepareYouTube();
  window.onYouTubeIframeAPIReady = show;
};
/** Loads YouTube's script ahead, as a song will need it. */
window.prepareYouTube = () => {
  if (document.getElementById('youtube-api')) return;
  const script = document.createElement('script');
  script.id = 'youtube-api';
  script.src = 'https://www.youtube.com/iframe_api';
  script.onerror = () => script.remove(); // Tried again with the next video.
  document.head.append(script);
};
