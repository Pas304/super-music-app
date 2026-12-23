import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/equalizer.dart';
import '../core/app_controller.dart';
import 'track_list.dart';

class EqualizerPage extends StatelessWidget {
  const EqualizerPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final gains = app.eqGains;
    List<double> withBand(int band, double gain) => [...gains]..[band] = gain;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageHeader('Equalizer'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final MapEntry(key: name, value: preset)
                  in eqPresets.entries)
                ChoiceChip(
                  label: Text(name),
                  selected: listEquals(preset, gains),
                  onSelected: (_) => app.commitEqualizer(preset),
                ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(16) + listPadding(context),
            child: Row(
              children: [
                for (final (i, hz) in eqBands.indexed)
                  Expanded(
                    child: Column(
                      children: [
                        Text(gains[i].round().toString()),
                        Expanded(
                          child: RotatedBox(
                            quarterTurns: 3,
                            child: Slider(
                              value: gains[i],
                              min: -eqMaxGain,
                              max: eqMaxGain,
                              divisions: (eqMaxGain * 2).round(),
                              semanticFormatterCallback: (v) =>
                                  '$hz hertz, ${v.round()} decibels',
                              onChanged: (v) =>
                                  app.previewEqualizer(withBand(i, v)),
                              onChangeEnd: (v) =>
                                  app.commitEqualizer(withBand(i, v)),
                            ),
                          ),
                        ),
                        Text(hz < 1000 ? '$hz' : '${hz ~/ 1000}k'),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
