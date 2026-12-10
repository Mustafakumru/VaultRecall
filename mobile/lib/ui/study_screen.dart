import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../core/fsrs.dart';
import '../data/local_store.dart';
import '../l10n/gen/app_localizations.dart';
import 'interval_format.dart';
import 'occlusion/canvas_mapper.dart';
import 'page_image.dart';

/// FSRS v5 review session (spec 03 §4), "Hide All, Guess One": every mask hidden, the target marked "?";
/// reveal opens the target. Ratings go through LocalStore (offline, atomic) and the queue advances.
class StudyScreen extends StatefulWidget {
  const StudyScreen({super.key, required this.services, this.clock = DateTime.now});

  final AppServices services;
  final DateTime Function() clock;

  @override
  State<StudyScreen> createState() => _StudyScreenState();
}

class _StudyScreenState extends State<StudyScreen> {
  List<DueCard>? _queue;
  bool _revealed = false;
  bool _rating = false;

  AppServices get _s => widget.services;

  @override
  void initState() {
    super.initState();
    _s.changes.addListener(_onChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _s.changes.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    // Only refill when idle: a sync landing mid-card must not swap the card under the user's thumb.
    if (!_revealed && !_rating) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final cards = await _s.store.dueCards();
    if (mounted) {
      setState(() {
        _queue = cards;
        _revealed = false;
      });
    }
  }

  Future<void> _rate(DueCard card, Rating rating) async {
    setState(() => _rating = true);
    try {
      await _s.store.review(card.itemId, rating);
      if (!mounted) {
        return;
      }
      setState(() {
        _queue = _queue!.where((c) => c.itemId != card.itemId).toList();
        _revealed = false;
      });
    } finally {
      if (mounted) {
        setState(() => _rating = false);
      }
      _s.afterLocalWrite(); // badge + debounced sync; reloads the queue (Again cards come back when due)
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final queue = _queue;
    if (queue == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (queue.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, spacing: 12, children: [
          const Icon(Icons.celebration_outlined, size: 56),
          Text(l.studyDone, style: Theme.of(context).textTheme.titleMedium),
        ]),
      );
    }
    final card = queue.first;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text(l.studyRemaining(queue.length), style: Theme.of(context).textTheme.labelLarge),
      ),
      Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _revealed ? null : () => setState(() => _revealed = true), // tap anywhere reveals
          child: Padding(padding: const EdgeInsets.all(12), child: _CardFace(card: card, revealed: _revealed, l: l)),
        ),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: _revealed
              ? _RatingBar(card: card, now: widget.clock(), enabled: !_rating, onRate: (r) => _rate(card, r))
              : SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                      key: const Key('study-reveal'),
                      onPressed: () => setState(() => _revealed = true),
                      child: Text(l.studyShowAnswer)),
                ),
        ),
      ),
    ]);
  }
}

class _CardFace extends StatelessWidget {
  const _CardFace({required this.card, required this.revealed, required this.l});

  final DueCard card;
  final bool revealed;
  final AppLocalizations l;

  @override
  Widget build(BuildContext context) {
    final masks = card.masks;
    if (masks == null) {
      // text_card (or a malformed occlusion card): prompt, then answer.
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, spacing: 16, children: [
          Text(card.promptText ?? '', style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
          if (revealed) Text(card.answerText ?? '', textAlign: TextAlign.center),
        ]),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return PageImageLoader(
      path: card.localImagePath,
      placeholderLabel: l.pageImageMissing,
      builder: (context, image, size) => LayoutBuilder(builder: (context, c) {
        final mapper = CanvasMapper(c.biggest, size);
        return Stack(fit: StackFit.expand, children: [
          Positioned.fromRect(rect: mapper.imageRect, child: image),
          CustomPaint(
            painter: _StudyPainter(
              mapper: mapper,
              masks: masks,
              revealed: revealed,
              hidden: scheme.outline,
              target: scheme.tertiary,
              onTarget: scheme.onTertiary,
            ),
          ),
        ]);
      }),
    );
  }
}

class _StudyPainter extends CustomPainter {
  _StudyPainter({
    required this.mapper,
    required this.masks,
    required this.revealed,
    required this.hidden,
    required this.target,
    required this.onTarget,
  });

  final CanvasMapper mapper;
  final OcclusionMasks masks;
  final bool revealed;
  final Color hidden;
  final Color target;
  final Color onTarget;

  @override
  void paint(Canvas canvas, Size size) {
    final ctxPaint = Paint()..color = hidden; // siblings stay hidden, neutral
    for (final m in masks.context) {
      canvas.drawRRect(RRect.fromRectAndRadius(mapper.toScreen(m), const Radius.circular(3)), ctxPaint);
    }
    final r = RRect.fromRectAndRadius(mapper.toScreen(masks.target), const Radius.circular(3));
    if (revealed) {
      canvas
        ..drawRRect(r, Paint()..color = target.withValues(alpha: 0.18))
        ..drawRRect(
            r,
            Paint()
              ..color = target
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3);
      return;
    }
    canvas.drawRRect(r, Paint()..color = target);
    final tp = TextPainter(
      text: TextSpan(
          text: '?',
          style: TextStyle(color: onTarget, fontWeight: FontWeight.bold, fontSize: (r.height * 0.7).clamp(10, 48))),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, r.center - Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  @override
  bool shouldRepaint(_StudyPainter old) =>
      old.revealed != revealed || old.masks != masks || old.mapper.imageRect != mapper.imageRect;
}

class _RatingBar extends StatelessWidget {
  const _RatingBar({required this.card, required this.now, required this.enabled, required this.onRate});

  final DueCard card;
  final DateTime now;
  final bool enabled;
  final ValueChanged<Rating> onRate;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final labels = {
      Rating.again: l.ratingAgain,
      Rating.hard: l.ratingHard,
      Rating.good: l.ratingGood,
      Rating.easy: l.ratingEasy,
    };
    return Row(spacing: 8, children: [
      for (final rating in Rating.values)
        Expanded(
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
            // Same deterministic scheduler LocalStore.review uses: the preview IS the outcome.
            Text(formatInterval(l, FsrsScheduler.standard.review(card.schedule, rating, now).nextDueAt.difference(now)),
                style: Theme.of(context).textTheme.labelSmall),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonal(
                key: Key('rate-${rating.name}'),
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                onPressed: enabled ? () => onRate(rating) : null,
                child: Text(labels[rating]!, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ]),
        ),
    ]);
  }
}
