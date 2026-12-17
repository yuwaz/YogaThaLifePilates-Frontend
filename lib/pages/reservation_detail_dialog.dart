import 'package:flutter/material.dart';
import '../models/reservation.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_design_tokens.dart';

class ReservationDetailDialog extends StatelessWidget {
  /// Result popped when the member row is tapped; the caller closes the
  /// dialog first (via this pop) and then navigates to the member profile.
  static const String openMemberResult = 'openMember';

  final Reservation reservation;
  final VoidCallback? onEdit;

  /// Whether the viewer may open this member's profile; the member row is
  /// only tappable (with a chevron) when true.
  final bool canOpenMember;

  const ReservationDetailDialog({
    Key? key,
    required this.reservation,
    this.onEdit,
    this.canOpenMember = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    Color? memberTypeColor;
    try {
      final hex = reservation.memberTypeColor.replaceAll('#', '');
      memberTypeColor = Color(int.parse('FF$hex', radix: 16));
    } catch (_) {
      memberTypeColor = AppDesignTokens.backgroundSecondary;
    }
    return AlertDialog(
      title: Text(
        loc?.translate('reservationDetails') ?? 'Reservation Details',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            key: const ValueKey('reservationMemberRow'),
            borderRadius: BorderRadius.circular(6),
            onTap: canOpenMember
                ? () => Navigator.of(context).pop(openMemberResult)
                : null,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${loc?.translate('member') ?? 'Member'}: ${reservation.memberName}',
                    style: AppTypography.bodyStrong,
                  ),
                ),
                if (canOpenMember)
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AppDesignTokens.textSecondary,
                  ),
              ],
            ),
          ),
          Row(
            children: [
              Container(
                width: 16,
                height: 16,
                margin: const EdgeInsets.only(right: 6),
                decoration: BoxDecoration(
                  color: memberTypeColor,
                  shape: BoxShape.circle,
                ),
              ),
              Text(
                reservation.memberTypeName,
                style: AppTypography.bodyStrong.copyWith(
                  color: memberTypeColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          Text('${loc?.translate('salon') ?? 'Salon'}: ${reservation.salonId}'),
          Text(
            '${loc?.translate('equipment') ?? 'Equipment'}: ${reservation.equipmentId}',
          ),
          Text(
            '${loc?.translate('date') ?? 'Date'}: ${reservation.date.year}-${reservation.date.month.toString().padLeft(2, '0')}-${reservation.date.day.toString().padLeft(2, '0')}',
          ),
          Text(
            '${loc?.translate('time') ?? 'Time'}: ${reservation.hour.toString().padLeft(2, '0')}:${reservation.minute.toString().padLeft(2, '0')}',
          ),
        ],
      ),
      actions: [
        OutlinedButton.icon(
          style: AppButtonStyles.secondary,
          onPressed: onEdit,
          icon: const Icon(AppIcons.edit, size: 18),
          label: Text(loc?.translate('edit') ?? 'Edit'),
        ),
        ElevatedButton.icon(
          style: AppButtonStyles.destructive,
          onPressed: () async {
            if (reservation.recurrenceGroupId != null &&
                reservation.recurrenceGroupId!.isNotEmpty) {
              await showDialog<String>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Rezervasyonu Sil'),
                  content: const Text(
                    'Bu tekrarlı bir rezervasyon. Ne yapmak istiyorsunuz?',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('İptal'),
                    ),
                    TextButton(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        Navigator.of(context).pop('single');
                      },
                      child: const Text('Sadece Bu Rezervasyon'),
                    ),
                    TextButton(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        Navigator.of(context).pop('future');
                      },
                      child: const Text('Bu ve Gelecek Rezervasyonlar'),
                    ),
                  ],
                ),
              );
            } else {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(
                    loc?.translate('deleteReservation') ?? 'Delete Reservation',
                  ),
                  content: Text(
                    loc?.translate('deleteReservationConfirm') ??
                        'Are you sure you want to delete this reservation?',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: Text(loc?.translate('cancel') ?? 'Cancel'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: Text(
                        loc?.translate('delete') ?? 'Delete',
                        style: AppTypography.button.copyWith(
                          color: AppDesignTokens.destructive,
                        ),
                      ),
                    ),
                  ],
                ),
              );
              if (confirmed == true) {
                Navigator.of(context).pop('single');
              }
            }
          },
          icon: const Icon(AppIcons.delete, size: 18),
          label: Text(loc?.translate('delete') ?? 'Delete'),
        ),
        TextButton.icon(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(AppIcons.close, size: 18),
          label: Text(loc?.translate('close') ?? 'Close'),
        ),
      ],
    );
  }
}
