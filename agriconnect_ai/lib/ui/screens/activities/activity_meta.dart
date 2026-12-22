import 'package:flutter/material.dart';

const activityTypes = <String>[
  'planting',
  'watering',
  'fertilizing',
  'pest_control',
  'weeding',
  'harvesting',
  'pruning',
  'scouting',
  'other',
];

String activityTypeLabel(String type) {
  switch (type) {
    case 'planting':
      return 'Planting';
    case 'watering':
      return 'Watering / irrigation';
    case 'fertilizing':
      return 'Fertilizing';
    case 'pest_control':
      return 'Pest or disease control';
    case 'weeding':
      return 'Weeding';
    case 'harvesting':
      return 'Harvesting';
    case 'pruning':
      return 'Pruning';
    case 'scouting':
      return 'Scouting';
    default:
      return 'Other';
  }
}

IconData activityTypeIcon(String type) {
  switch (type) {
    case 'planting':
      return Icons.grass_outlined;
    case 'watering':
      return Icons.water_drop_outlined;
    case 'fertilizing':
      return Icons.compost_outlined;
    case 'pest_control':
      return Icons.bug_report_outlined;
    case 'weeding':
      return Icons.content_cut_outlined;
    case 'harvesting':
      return Icons.shopping_basket_outlined;
    case 'pruning':
      return Icons.cut_outlined;
    case 'scouting':
      return Icons.search_outlined;
    default:
      return Icons.edit_note_outlined;
  }
}
