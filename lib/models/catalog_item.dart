class CatalogItem {
  final String id;
  final String itemType;
  final String category;
  final String? subcategory;
  final String name;
  final double? defaultPrice;
  final bool isActive;

  const CatalogItem({
    required this.id,
    required this.itemType,
    required this.category,
    this.subcategory,
    required this.name,
    this.defaultPrice,
    this.isActive = true,
  });

  factory CatalogItem.fromJson(Map<String, dynamic> json) {
    return CatalogItem(
      id: json['id']?.toString() ?? '',
      itemType: json['itemType']?.toString() == 'product' ? 'product' : 'service',
      category: json['category']?.toString() ?? 'General',
      subcategory: json['subcategory']?.toString(),
      name: json['name']?.toString() ?? '',
      defaultPrice: json['defaultPrice'] is num ? (json['defaultPrice'] as num).toDouble() : null,
      isActive: json['isActive'] ?? true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'itemType': itemType,
      'category': category,
      if (subcategory != null) 'subcategory': subcategory,
      'name': name,
      if (defaultPrice != null) 'defaultPrice': defaultPrice,
      'isActive': isActive,
    };
  }

  String get groupLabel {
    final typeLabel = itemType == 'product' ? 'Product' : 'Service';
    if (subcategory != null && subcategory!.trim().isNotEmpty) {
      return '$typeLabel • $category › $subcategory';
    }
    return '$typeLabel • $category';
  }
}
