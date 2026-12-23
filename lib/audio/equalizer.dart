import 'dart:math';

const eqBands = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
const eqMaxGain = 12.0;

const eqPresets = <String, List<double>>{
  'Flat': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  'Bass boost': [7, 6, 5, 3, 1, 0, 0, 0, 0, 0],
  'Treble boost': [0, 0, 0, 0, 0, 1, 3, 5, 6, 7],
  'Vocal': [-3, -2, -1, 1, 3, 4, 4, 3, 1, 0],
  'Rock': [5, 4, 3, 1, -1, -1, 1, 3, 4, 5],
  'Electronic': [6, 5, 2, 0, -2, 1, 0, 2, 5, 6],
  'Acoustic': [4, 3, 2, 1, 1, 1, 2, 3, 3, 2],
  'Loudness': [6, 4, 0, 0, -2, 0, -1, -3, 4, 2],
};

/// The mpv `af` value for ten band gains in dB. Flat means no filter at all.
/// The bundled engines ship only the `equalizer` filter, hence [eqPreamp].
String eqFilter(List<double> gains) {
  if (gains.every((g) => g == 0)) return '';
  final bands = [
    for (final (i, hz) in eqBands.indexed)
      if (gains[i] != 0)
        'equalizer=f=$hz:t=o:w=1:g=${gains[i].toStringAsFixed(1)}',
  ];
  // Float samples leave headroom for boosts until the pre-amp lowers them.
  return 'format=format=floatp,lavfi=[${bands.join(',')}]';
}

/// Output gain in dB that cancels the largest boost, so it cannot clip.
double eqPreamp(List<double> gains) => min(0, -gains.reduce(max));
