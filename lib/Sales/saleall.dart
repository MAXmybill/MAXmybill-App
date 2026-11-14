import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:heroicons/heroicons.dart';
import 'package:maxmybill/Colors.dart';
import 'package:provider/provider.dart';
import 'package:maxmybill/models/cart_item.dart';
import 'package:maxmybill/Sales/Bill.dart';
import 'package:maxmybill/components/barcode_scanner.dart';
import 'package:maxmybill/Sales/components/common_widgets.dart';
import 'package:maxmybill/utils/firestore_service.dart';
import 'package:maxmybill/utils/translation_helper.dart';
import 'package:maxmybill/utils/amount_formatter.dart';
import 'package:maxmybill/utils/responsive_helper.dart';
import 'package:maxmybill/services/local_stock_service.dart';
import 'package:maxmybill/services/cart_service.dart';
import 'package:maxmybill/services/currency_service.dart';

import '../Stocks/Stock.dart';

class SaleAllPage extends StatefulWidget {
  final String uid;
  final String? userEmail;
  final Map<String, dynamic>? savedOrderData;
  final List<CartItem>? initialCartItems;
  final Function(List<CartItem>)? onCartChanged;
  final String? savedOrderId;
  final bool isQuotationMode;
  final Function(bool)? onSearchFocusChanged;
  final String? customerPhone;
  final String? customerName;
  final String? customerGST;
  final void Function(String?, String?, String?)? onCustomerChanged;

  const SaleAllPage({
    super.key,
    required this.uid,
    this.userEmail,
    this.savedOrderData,
    this.initialCartItems,
    this.onCartChanged,
    this.savedOrderId,
    this.isQuotationMode = false,
    this.onSearchFocusChanged,
    this.customerPhone,
    this.customerName,
    this.customerGST,
    this.onCustomerChanged,
  });

  @override
  State<SaleAllPage> createState() => _SaleAllPageState();
}

class _SaleAllPageState extends State<SaleAllPage> {
  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  final List<CartItem> _cart = [];
  String _query = '';
  String _selectedCategory = '';
  bool _isSearchFocused = false;
  bool _keepListOnSearchClear = false;

  Stream<QuerySnapshot>? _productsStream;
  bool _isLoadingStream = true;
  final List<String> _categories = [];
  bool _isLoadingCategories = true;
  bool _showFavoritesOnly = false;

  // Customer selection
  String? _selectedCustomerPhone;
  String? _selectedCustomerName;
  String? _selectedCustomerGST;

  // Saved order tracking
  String? _savedOrderName;

  // +1 animation tracking
  String? _animatingProductId;
  int _animationCounter = 0;

  // Barcode scan debounce tracking to prevent duplicate adds
  String? _lastScannedBarcodeInSales;
  DateTime? _lastBarcodeScanTimeInSales;
  Map<String, dynamic>? _lastScannedBarcodeFeedback;

  // Currency symbol
  String _currencySymbol = '';

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() {
      final text = _searchCtrl.text.toLowerCase();
      if (text.isEmpty && _keepListOnSearchClear) {
        setState(() {});
        return;
      }
      _keepListOnSearchClear = false;
      setState(() => _query = text);
    });
    _initializeProductsStream();

    // Always extract orderName from savedOrderData if available
    if (widget.savedOrderData != null) {
      _savedOrderName = widget.savedOrderData!['orderName'] as String?;
    }

    // Load cart items
    if (widget.initialCartItems != null) {
      _cart.addAll(widget.initialCartItems!);
    } else if (widget.savedOrderData != null) {
      // Only load items from savedOrderData if initialCartItems not provided
      final items = widget.savedOrderData!['items'] as List?;
      if (items != null) {
        for (var item in items) {
          // Read multiple taxes (new format) or fall back to legacy
          List<Map<String, dynamic>>? itemTaxes;
          if (item['taxes'] is List && (item['taxes'] as List).isNotEmpty) {
            itemTaxes = (item['taxes'] as List).map((t) => Map<String, dynamic>.from(t as Map)).toList();
          }
          _cart.add(CartItem(
            productId: item['productId'] ?? '',
            name: item['name'] ?? '',
            price: (item['price'] ?? 0.0).toDouble(),
            cost: (item['cost'] ?? 0.0).toDouble(),
            quantity: (item['quantity'] ?? 1).toDouble(),
            category: item['category'] as String?,
            taxes: itemTaxes,
            taxName: item['taxName'] as String?,
            taxPercentage: item['taxPercentage'] != null ? (item['taxPercentage'] as num).toDouble() : null,
            taxType: item['taxType'] as String?,
          ));
        }
      }
    }

    _selectedCustomerPhone = widget.customerPhone;
    _selectedCustomerName = widget.customerName;
    _selectedCustomerGST = widget.customerGST;

    // Load currency symbol
    _currencySymbol = CurrencyService().symbolWithSpace;
    _loadCurrencySymbol();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {
          _selectedCategory = context.tr('all');
        });
      }
    });
  }

  @override
  void didUpdateWidget(SaleAllPage oldWidget) {
    super.didUpdateWidget(oldWidget);

    // Sync cart from parent when initialCartItems change
    // This handles edits made in NewSale.dart cart overlay
    if (widget.initialCartItems != null &&
        widget.initialCartItems != oldWidget.initialCartItems) {
      // Cart was updated from parent - sync it
      setState(() {
        _cart.clear();
        _cart.addAll(widget.initialCartItems!);
      });
    } else if (widget.initialCartItems == null && oldWidget.initialCartItems != null) {
      // Parent explicitly cleared the cart (e.g., from clear button)
      setState(() {
        _cart.clear();
        _savedOrderName = null; // Clear saved order name when cart is cleared
      });
    }

    // Sync customer info
    if (widget.customerPhone != oldWidget.customerPhone ||
        widget.customerName != oldWidget.customerName ||
        widget.customerGST != oldWidget.customerGST) {
      _selectedCustomerPhone = widget.customerPhone;
      _selectedCustomerName = widget.customerName;
      _selectedCustomerGST = widget.customerGST;
    }
  }


  Future<void> _loadCurrencySymbol() async {
    try {
      final doc = await FirestoreService().getCurrentStoreDoc();
      if (doc != null && doc.exists && mounted) {
        final data = doc.data() as Map<String, dynamic>?;
        setState(() {
          _currencySymbol = CurrencyService.getSymbolWithSpace(data?['currency']);
        });
      }
    } catch (e) {
      debugPrint('Error loading currency: $e');
    }
  }


  Future<void> _initializeProductsStream() async {
    try {
      final collection = await FirestoreService().getStoreCollection('Products');
      final stream = collection.snapshots();
      _loadCategories();

      // Start real-time stock sync: whenever currentStock changes in Firestore
      // (from another device, a completed sale, or manual edit), the local
      // cache is updated instantly so stock availability is always accurate.
      LocalStockService().startListening(collection);

      if (mounted) {
        setState(() {
          _productsStream = stream;
          _isLoadingStream = false;
        });
      }
    } catch (e) {
      debugPrint('⚠️ Error initializing products stream: $e, retrying in 1s...');
      await Future.delayed(const Duration(seconds: 1));
      if (!mounted) return;
      try {
        final collection = await FirestoreService().getStoreCollection('Products');
        final stream = collection.snapshots();
        _loadCategories();
        LocalStockService().startListening(collection);

        if (mounted) {
          setState(() {
            _productsStream = stream;
            _isLoadingStream = false;
          });
        }
      } catch (retryError) {
        debugPrint('❌ Failed to load products stream on retry: $retryError');
        if (mounted) {
          setState(() {
            _isLoadingStream = false;
          });
        }
      }
    }
  }

  Future<void> _loadCategories() async {
    try {
      final collection = await FirestoreService().getStoreCollection('Products');
      final snap = await collection.get();

      final categorySet = <String>{};

      for (var doc in snap.docs) {
        final data = doc.data() as Map<String, dynamic>;
        final cat = data['category'] ?? 'General';
        // Exclude 'Low Stock' from categories
        if (cat.toString().isNotEmpty && cat.toString() != 'Low Stock') {
          categorySet.add(cat.toString());
        }
      }

      if (mounted) {
        setState(() {
          _categories.clear();
          _categories.add('All');
          _categories.add('Favorite');
          _categories.addAll(categorySet.toList()..sort());
          _isLoadingCategories = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoadingCategories = false);
    }
  }

  @override
  void dispose() {
    LocalStockService().stopListening();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _loadOrder(Map<String, dynamic> data) {
    setState(() {
      // Extract order name if available
      _savedOrderName = data['orderName'] as String?;

      final items = data['items'] as List?;
      if (items != null) {
        for (var item in items) {
          _cart.add(CartItem(
            productId: item['productId'] ?? '',
            name: item['name'] ?? '',
            price: (item['price'] ?? 0.0).toDouble(),
            cost: (item['cost'] ?? 0.0).toDouble(),
            quantity: (item['quantity'] ?? 1).toDouble(),
            category: item['category'] as String?,
          ));
        }
      }
    });
  }

  double get _total => _cart.fold(0.0, (sum, item) => sum + item.totalWithTax);

  List<QueryDocumentSnapshot> _filterAndSortProducts(List<QueryDocumentSnapshot> items) {
    final allCategory = context.tr('all');
    final isShowAll = _selectedCategory.isEmpty || _selectedCategory == allCategory;

    var list = items.where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      final name = (data['itemName'] ?? '').toString().toLowerCase();
      final barcode = (data['barcode'] ?? '').toString().toLowerCase();
      final productCode = (data['productCode'] ?? '').toString().toLowerCase();
      if (!name.contains(_query) && !barcode.contains(_query) && !productCode.contains(_query)) return false;
      if (_showFavoritesOnly) return data['isFavorite'] == true;
      if (isShowAll) return true;
      return (data['category'] ?? 'General').toString() == _selectedCategory;
    }).toList();

    list.sort((a, b) {
      final dA = a.data() as Map<String, dynamic>;
      final dB = b.data() as Map<String, dynamic>;
      final rawA = dA['productCode'];
      final rawB = dB['productCode'];
      final numA = rawA is int ? rawA : int.tryParse(rawA?.toString() ?? '');
      final numB = rawB is int ? rawB : int.tryParse(rawB?.toString() ?? '');
      if (numA != null && numB != null) return numA.compareTo(numB);
      if (numA != null) return -1;
      if (numB != null) return 1;
      return (rawA?.toString() ?? '').compareTo(rawB?.toString() ?? '');
    });

    return list;
  }

  // Helper function to format category names: First letter uppercase, rest lowercase
  String _formatCategoryName(String name) {
    if (name.isEmpty) return name;
    return name[0].toUpperCase() + name.substring(1).toLowerCase();
  }

  /// Parses taxes list from product data. Reads new `taxes` array or falls back to legacy single tax fields.
  List<Map<String, dynamic>>? _parseTaxesFromData(Map<String, dynamic> data) {
    final rawTaxes = data['taxes'];
    if (rawTaxes is List && rawTaxes.isNotEmpty) {
      return rawTaxes.map((t) {
        final m = Map<String, dynamic>.from(t as Map);
        if (m['percentage'] != null) {
          m['percentage'] = (m['percentage'] as num).toDouble();
        }
        return m;
      }).toList();
    }
    return null; // Let CartItem handle legacy fields via taxName/taxPercentage
  }

  double _reservedQuantityForProduct(String productId) {
    return _cart
        .where((item) => item.productId == productId)
        .fold(0.0, (sum, item) => sum + item.quantity);
  }

  void _showWeightInputDialog(String id, String name, double price, double cost, bool stockEnabled, double stock,
      {String? taxName, double? taxPercentage, String? taxType, List<Map<String, dynamic>>? taxes, String? category}) {
    final gramController = TextEditingController();
    final kgController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Row(
          children: [
            Container(
              padding: R.all(context, 8),
              decoration: BoxDecoration(
                color: kPrimaryColor.withOpacity(0.1),
                shape: BoxShape.circle,
              ),
              child: HeroIcon(HeroIcons.scale, color: kPrimaryColor, size: R.sp(context, 24)),
            ),
            SizedBox(width: R.sp(context, 12)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Enter Weight',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: R.sp(context, 18)),
                  ),
                  Text(
                    name,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: R.sp(context, 14),
                      color: kPrimaryColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Gram input
            ValueListenableBuilder<TextEditingValue>(
      valueListenable: gramController,
      builder: (context, value, _) {
        final bool hasText = value.text.isNotEmpty;
        return TextField(
                controller: gramController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: R.sp(context, 16)),
                decoration: InputDecoration(
                  labelText: 'Grams',
                  suffixText: 'g',
                  suffixStyle: TextStyle(color: kPrimaryColor, fontWeight: FontWeight.w700, fontSize: R.sp(context, 14)),
                  filled: true,
                  fillColor: const Color(0xFFF8F9FA),
                  contentPadding: EdgeInsets.symmetric(horizontal: R.sp(context, 16), vertical: R.sp(context, 14)),
                  border: OutlineInputBorder(borderRadius: R.radius(context, 12), borderSide: BorderSide(color: hasText ? kPrimaryColor : kGrey200, width: hasText ? 1.5 : 1.0)),
                  enabledBorder: OutlineInputBorder(borderRadius: R.radius(context, 12), borderSide: BorderSide(color: hasText ? kPrimaryColor : kGrey200, width: hasText ? 1.5 : 1.0)),
                  focusedBorder: OutlineInputBorder(borderRadius: R.radius(context, 12), borderSide: const BorderSide(color: kPrimaryColor, width: 2.0)),
                  labelStyle: TextStyle(color: hasText ? kPrimaryColor : kBlack54, fontSize: R.sp(context, 13), fontWeight: FontWeight.w600),
                  floatingLabelStyle: TextStyle(color: hasText ? kPrimaryColor : kPrimaryColor, fontSize: R.sp(context, 11), fontWeight: FontWeight.w900),
                ),
                onChanged: (value) { if (value.isNotEmpty && kgController.text.isNotEmpty) { kgController.clear(); } },
        );
      },
    ),
            SizedBox(height: R.sp(context, 12)),
            // OR text
            Text(
              'OR',
              style: TextStyle(
                color: kBlack54,
                fontWeight: FontWeight.w700,
                fontSize: R.sp(context, 12),
              ),
            ),
            SizedBox(height: R.sp(context, 12)),
            // Kilogram input
            ValueListenableBuilder<TextEditingValue>(
      valueListenable: kgController,
      builder: (context, value, _) {
        final bool hasText = value.text.isNotEmpty;
        return TextField(
                controller: kgController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: R.sp(context, 16)),
                decoration: InputDecoration(
                  labelText: 'Kilograms',
                  suffixText: 'kg',
                  suffixStyle: TextStyle(color: kPrimaryColor, fontWeight: FontWeight.w700, fontSize: R.sp(context, 14)),
                  filled: true,
                  fillColor: const Color(0xFFF8F9FA),
                  contentPadding: EdgeInsets.symmetric(horizontal: R.sp(context, 16), vertical: R.sp(context, 14)),
                  border: OutlineInputBorder(borderRadius: R.radius(context, 12), borderSide: BorderSide(color: hasText ? kPrimaryColor : kGrey200, width: hasText ? 1.5 : 1.0)),
                  enabledBorder: OutlineInputBorder(borderRadius: R.radius(context, 12), borderSide: BorderSide(color: hasText ? kPrimaryColor : kGrey200, width: hasText ? 1.5 : 1.0)),
                  focusedBorder: OutlineInputBorder(borderRadius: R.radius(context, 12), borderSide: const BorderSide(color: kPrimaryColor, width: 2.0)),
                  labelStyle: TextStyle(color: hasText ? kPrimaryColor : kBlack54, fontSize: R.sp(context, 13), fontWeight: FontWeight.w600),
                  floatingLabelStyle: TextStyle(color: hasText ? kPrimaryColor : kPrimaryColor, fontSize: R.sp(context, 11), fontWeight: FontWeight.w900),
                ),
                onChanged: (value) { if (value.isNotEmpty && gramController.text.isNotEmpty) { gramController.clear(); } },
        );
      },
    ),
            SizedBox(height: R.sp(context, 16)),
            // Price info
            Container(
              padding: R.all(context, 12),
              decoration: BoxDecoration(
                color: kPrimaryColor.withOpacity(0.05),
                borderRadius: R.radius(context, 8),
                border: Border.all(color: kPrimaryColor.withOpacity(0.2)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Price per kg: ',
                    style: TextStyle(
                      color: kBlack54,
                      fontSize: R.sp(context, 13),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${CurrencyService().symbol}${AmountFormatter.format(price)}',
                    style: TextStyle(
                      color: kPrimaryColor,
                      fontSize: R.sp(context, 15),
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'Cancel',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: kBlack54,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              double finalQuantity = 0.0;

              // Check if gram is entered
              if (gramController.text.isNotEmpty) {
                try {
                  final grams = double.parse(gramController.text);
                  finalQuantity = grams / 1000; // Convert grams to kg
                } catch (e) {
                  CommonWidgets.showSnackBar(
                    context,
                    'Please enter a valid number',
                    bgColor: kErrorColor,
                  );
                  return;
                }
              }
              // Check if kg is entered
              else if (kgController.text.isNotEmpty) {
                try {
                  finalQuantity = double.parse(kgController.text);
                } catch (e) {
                  CommonWidgets.showSnackBar(
                    context,
                    'Please enter a valid number',
                    bgColor: kErrorColor,
                  );
                  return;
                }
              }
              // No input
              else {
                CommonWidgets.showSnackBar(
                  context,
                  'Please enter weight in grams or kilograms',
                  bgColor: kOrange,
                );
                return;
              }

              // Validate quantity
              if (finalQuantity <= 0) {
                CommonWidgets.showSnackBar(
                  context,
                  'Weight must be greater than 0',
                  bgColor: kErrorColor,
                );
                return;
              }

              Navigator.pop(ctx);
              _addToCart(id, name, price, cost, stockEnabled, stock, finalQuantity,
                  taxName: taxName, taxPercentage: taxPercentage, taxType: taxType, taxes: taxes, category: category);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: kPrimaryColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Text(
              'Add to Cart',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: kWhite,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _clearSearchBarKeepList() {
    if (_searchCtrl.text.isNotEmpty) {
      _keepListOnSearchClear = true;
      _searchCtrl.clear();
    }
  }

  bool _addToCart(String id, String name, double price, double cost, bool stockEnabled, double stock, double quantity,
      {String? taxName, double? taxPercentage, String? taxType, List<Map<String, dynamic>>? taxes, String? category}) {
    final idx = _cart.indexWhere((item) => item.productId == id);

    if (idx != -1) {
      if (stockEnabled && (_cart[idx].quantity + quantity) > stock) {
        CommonWidgets.showSnackBar(
          context,
          context.tr('max_stock_reached').replaceFirst('{0}', stock.toInt().toString()),
          bgColor: kErrorColor,
        );
        return false;
      }
      // Move the item to the most-recent position so it shows at the top
      // of the cart and receives the highlight (not the previously added item).
      final existing = _cart.removeAt(idx);
      existing.quantity += quantity;
      _cart.add(existing);
    } else {
      if (stockEnabled && stock < quantity) {
        CommonWidgets.showSnackBar(context, context.tr('out_of_stock'), bgColor: kErrorColor);
        return false;
      }
      _cart.add(CartItem(
        productId: id,
        name: name,
        price: price,
        cost: cost,
        quantity: quantity,
        category: category,
        taxes: taxes,
        taxName: taxName,
        taxPercentage: taxPercentage,
        taxType: taxType,
      ));
    }

    // Update CartService BEFORE setState to keep them in sync during the rebuild.
    // This prevents the build() method from seeing cartService.cartItems.isEmpty
    // while _cart is non-empty, which would wrongly schedule a cart clear.
    if (!widget.isQuotationMode) {
      context.read<CartService>().updateCart(List<CartItem>.from(_cart));
    }

    setState(() {
      _animatingProductId = id;
      _animationCounter++;
    });

    Future.delayed(const Duration(milliseconds: 800), () {
      if (mounted && _animatingProductId == id) {
        setState(() {
          _animatingProductId = null;
        });
      }
    });

    _clearSearchBarKeepList();
    widget.onCartChanged?.call(_cart);
    return true;
  }

  void _openScanner() async {
    await Navigator.push(
      context,
      CupertinoPageRoute(
        builder: (ctx) => BarcodeScannerPage(onBarcodeScanned: _searchByBarcode),
      ),
    );
  }

  Future<dynamic> _searchByBarcode(String barcode) async {
    final cleanBarcode = barcode.trim();
    final now = DateTime.now();

    // Prevent duplicate scan of the exact same barcode within 2 seconds
    if (_lastScannedBarcodeInSales == cleanBarcode &&
        _lastBarcodeScanTimeInSales != null &&
        now.difference(_lastBarcodeScanTimeInSales!).inMilliseconds < 2000 &&
        _lastScannedBarcodeFeedback != null) {
      return _lastScannedBarcodeFeedback!;
    }

    // Cache context-dependent values before async gaps
    final localStockService = context.read<LocalStockService>();

    try {
      final collection = await FirestoreService().getStoreCollection('Products');
      final snap = await collection
          .where('barcode', isEqualTo: cleanBarcode)
          .limit(1)
          .get();

      if (!mounted) return {'success': false, 'message': 'Not mounted'};

      if (snap.docs.isEmpty) {
        _lastScannedBarcodeInSales = cleanBarcode;
        _lastBarcodeScanTimeInSales = now;
        _lastScannedBarcodeFeedback = null;
        return {
          'success': false,
          'message': context.tr('product_not_found'),
        };
      }

      final doc = snap.docs.first;
      final data = doc.data() as Map<String, dynamic>;
      final id = doc.id;
      final name = (data['itemName'] as String?) ?? 'Product';
      final price = (data['price'] ?? 0.0).toDouble();
      final cost = (data['costPrice'] ?? 0.0).toDouble();
      final stockEnabled = data['stockEnabled'] == true;
      final firestoreStock = (data['currentStock'] ?? 0.0).toDouble();
      final unit = (data['stockUnit'] ?? '').toString();

      // Cache the stock as double (NOT .toInt() — that was causing a type error)
      await localStockService.cacheStock(id, firestoreStock);

      if (!mounted) return {'success': false, 'message': 'Not mounted'};

      final stock = localStockService.hasStock(id)
          ? localStockService.getStock(id)
          : firestoreStock;

      final taxes = _parseTaxesFromData(data);
      final String? taxName = data['taxName'] as String?;
      final double? taxPercentage =
          data['taxPercentage'] != null ? (data['taxPercentage'] as num).toDouble() : null;
      final String? taxType = data['taxType'] as String?;
      final String? category = data['category'] as String?;

      // Weight-based items: show dialog first
      if (unit.toLowerCase() == 'kg' || unit.toLowerCase() == 'kilogram') {
        _showWeightInputDialog(
          id, name, price, cost, stockEnabled, stock,
          taxName: taxName,
          taxPercentage: taxPercentage,
          taxType: taxType,
          taxes: taxes,
          category: category,
        );
        _lastScannedBarcodeInSales = cleanBarcode;
        _lastBarcodeScanTimeInSales = now;
        _lastScannedBarcodeFeedback = {
          'success': true,
          'name': name,
          'quantity': 1.0,
          'isWeightBased': true,
        };
        return _lastScannedBarcodeFeedback!;
      }

      // Check stock before adding
      final existingIndex = _cart.indexWhere((item) => item.productId == id);
      final double currentInCart = (existingIndex != -1) ? _cart[existingIndex].quantity : 0.0;
      if (stockEnabled && (currentInCart + 1.0) > stock) {
        _lastScannedBarcodeInSales = cleanBarcode;
        _lastBarcodeScanTimeInSales = now;
        _lastScannedBarcodeFeedback = null;
        return {
          'success': false,
          'name': name,
          'message': context.tr('max_stock_reached').replaceFirst('{0}', stock.toInt().toString()),
        };
      }

      // All other items: add 1 unit directly
      final added = _addToCart(
        id, name, price, cost, stockEnabled, stock, 1.0,
        taxName: taxName,
        taxPercentage: taxPercentage,
        taxType: taxType,
        taxes: taxes,
        category: category,
      );

      if (!added) {
        _lastScannedBarcodeInSales = cleanBarcode;
        _lastBarcodeScanTimeInSales = now;
        _lastScannedBarcodeFeedback = null;
        return {
          'success': false,
          'name': name,
          'message': context.tr('out_of_stock'),
        };
      }

      final updatedIndex = _cart.indexWhere((item) => item.productId == id);
      final double currentQty = (updatedIndex != -1) ? _cart[updatedIndex].quantity : 1.0;

      _lastScannedBarcodeInSales = cleanBarcode;
      _lastBarcodeScanTimeInSales = now;
      _lastScannedBarcodeFeedback = {
        'success': true,
        'name': name,
        'quantity': currentQty,
        'price': price,
      };

      return _lastScannedBarcodeFeedback!;
    } catch (e, stack) {
      debugPrint('❌ _searchByBarcode error: $e\n$stack');
      return {
        'success': false,
        'message': e.toString(),
      };
    }
  }


  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;

    // Listen to CartService for changes (e.g., when cart is cleared from Bill page)
    // Only sync with CartService when NOT in quotation mode
    // Quotation mode has its own separate cart managed by nq.dart
    if (!widget.isQuotationMode) {
      final cartService = Provider.of<CartService>(context);

      // IMPORTANT: Only clear _cart when CartService is empty AND _cart was never
      // recently updated by _addToCart (which now pre-syncs CartService before setState).
      // We detect a genuine external clear by checking that CartService is empty
      // while _cart still has items — but only act if _cart items are NOT already
      // reflected in CartService (i.e., _addToCart did NOT just update it).
      //
      // Since _addToCart now calls CartService.updateCart before setState, after a
      // scan both cartService.cartItems and _cart will be non-empty during build,
      // so this block will NOT fire incorrectly.
      if (cartService.cartItems.isEmpty && _cart.isNotEmpty) {
        // Cart was cleared externally (e.g., after completing a sale in Bill page)
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            setState(() {
              _cart.clear();
              widget.onCartChanged?.call(_cart);
            });
          }
        });
      }
    }

    return PopScope(
      canPop: !_searchFocusNode.hasFocus,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        // If back is pressed while search is focused, unfocus it
        if (_searchFocusNode.hasFocus) {
          _searchFocusNode.unfocus();
        }
      },
      child: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        child: ColoredBox(
          color: kGreyBg,
          child: Column(
            children: [
              _buildHeader(w),
              Expanded(
                child: Column(
                  children: [
                    _buildCategorySelector(w),
                    Expanded(child: _buildProductGrid(w)),
                  ],
                ),
              ),
              // Always show action buttons (bottom bar)
              CommonWidgets.buildActionButtons(
                context: context,
                isQuotationMode: widget.isQuotationMode,
                savedOrderName: _savedOrderName,
                onSaveOrder: () {
                  if (_cart.isEmpty) return;
                  // Get savedOrderId from widget or CartService
                  final savedOrderId = widget.savedOrderId ?? context.read<CartService>().savedOrderId;
                  CommonWidgets.showSaveOrderDialog(
                    context: context,
                    uid: widget.uid,
                    cartItems: _cart,
                    totalBill: _total,
                    savedOrderId: savedOrderId,
                    savedOrderName: _savedOrderName,
                    savedOrderPhone: _selectedCustomerPhone,
                    onSuccess: (String orderName, String? orderId) {
                      // After saving/updating, clear the cart, saved order name AND savedOrderId
                      // This allows future saves to create new orders instead of updating
                      setState(() {
                        _savedOrderName = null; // Clear order name since cart is now empty
                        _cart.clear(); // Clear the cart
                      });
                      // Notify parent that cart is now empty
                      widget.onCartChanged?.call(_cart);
                      // Update CartService with empty cart AND clear savedOrderId
                      context.read<CartService>().updateCart([]);
                      context.read<CartService>().setSavedOrderId(null); // Clear savedOrderId to allow new saves
                    },
                  );
                },
                onCustomer: () {
                  CommonWidgets.showCustomerSelectionDialog(
                    context: context,
                    onCustomerSelected: (phone, name, gst) {
                      setState(() {
                        _selectedCustomerPhone = phone;
                        _selectedCustomerName = name;
                        _selectedCustomerGST = gst;
                      });
                      widget.onCustomerChanged?.call(phone, name, gst);
                    },
                    selectedCustomerPhone: _selectedCustomerPhone,
                  );
                },
                customerName: _selectedCustomerName,
                onBill: () {
                  if (_cart.isNotEmpty) {
                    Navigator.push(
                      context,
                      CupertinoPageRoute(
                        builder: (ctx) => BillPage(
                          uid: widget.uid,
                          userEmail: widget.userEmail,
                          cartItems: _cart,
                          totalAmount: _total,
                          savedOrderId: widget.savedOrderId,
                          customerPhone: _selectedCustomerPhone,
                          customerName: _selectedCustomerName,
                          customerGST: _selectedCustomerGST,
                        ),
                      ),
                    );
                  }
                },
                totalBill: _total,
                currencySymbol: _currencySymbol,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(double w) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      decoration: const BoxDecoration(
        color: kWhite,
        border: Border(bottom: BorderSide(color: kGrey200)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: R.sp(context, 42),
              decoration: BoxDecoration(
                borderRadius: R.radius(context, 12),
              ),
              child: ValueListenableBuilder<TextEditingValue>(
      valueListenable: _searchCtrl,
      builder: (context, value, _) {
        final bool hasText = value.text.isNotEmpty;
        return TextField(
                controller: _searchCtrl,
                focusNode: _searchFocusNode,
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: R.sp(context, 14), color: kBlack87),
                decoration: InputDecoration(
                  hintText: context.tr('search'),
                  hintStyle: TextStyle(color: kBlack54, fontSize: R.sp(context, 14)),
                  prefixIcon: Padding(
                    padding: R.all(context, 10),
                    child: HeroIcon(HeroIcons.magnifyingGlass, color: kPrimaryColor, size: R.sp(context, 18)),
                  ),
                  suffixIcon: (_searchFocusNode.hasFocus || hasText || _query.isNotEmpty)
                      ? IconButton(
                    icon: HeroIcon(HeroIcons.xMark, color: kPrimaryColor, size: R.sp(context, 18)),
                    onPressed: () {
                      _keepListOnSearchClear = false;
                      _searchCtrl.clear();
                      setState(() {
                        _query = '';
                      });
                      _searchFocusNode.unfocus();
                    },
                  )
                      : null,
                  filled: true,
                  fillColor: const Color(0xFFF8F9FA),
                  contentPadding: EdgeInsets.symmetric(horizontal: R.sp(context, 14), vertical: R.sp(context, 10)),
                  border: OutlineInputBorder(
                    borderRadius: R.radius(context, 12),
                    borderSide: BorderSide(color: hasText ? kPrimaryColor : kGrey200, width: hasText ? 1.5 : 1.0),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: R.radius(context, 12),
                    borderSide: BorderSide(color: hasText ? kPrimaryColor : kGrey200, width: hasText ? 1.5 : 1.0),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: R.radius(context, 12),
                    borderSide: const BorderSide(color: kPrimaryColor, width: 2.0),
                  ),
                  labelStyle: TextStyle(color: hasText ? kPrimaryColor : kBlack54, fontSize: R.sp(context, 13), fontWeight: FontWeight.w600),
                  floatingLabelStyle: TextStyle(color: hasText ? kPrimaryColor : kPrimaryColor, fontSize: R.sp(context, 11), fontWeight: FontWeight.w900),
                ),
              
);
      },
    ),
            ),
          ),
          SizedBox(width: R.sp(context, 10)),
          GestureDetector(
            onTap: _openScanner,
            child: Container(
              height: R.sp(context, 42),
              width: R.sp(context, 42),
              decoration: BoxDecoration(
                color: Color(0xFFC9A227),
                borderRadius: R.radius(context, 12),
              ),
              child: const HeroIcon(HeroIcons.qrCode, color: kWhite, size: 20),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategorySelector(double w) {
    if (_isLoadingCategories) return const LinearProgressIndicator(minHeight: 2, color: kPrimaryColor);

    return Container(
      color: kWhite,
      padding: const EdgeInsets.fromLTRB(16, 6, 0, 6),
      child: SizedBox(
        height: 32,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          itemCount: _categories.length,
          itemBuilder: (context, index) {
            final cat = _categories[index];
            final isAll = cat == 'All';
            final isSelected = _selectedCategory == (isAll ? context.tr('all') : cat) || (_showFavoritesOnly && cat == 'Favorite');

            return GestureDetector(
              onTap: () {
                setState(() {
                  if (_searchCtrl.text.isEmpty) {
                    _keepListOnSearchClear = false;
                    _query = '';
                  }
                  if (cat == 'Favorite') {
                    _showFavoritesOnly = true;
                    _selectedCategory = cat;
                  } else {
                    _showFavoritesOnly = false;
                    _selectedCategory = (isAll ? context.tr('all') : cat);
                  }
                });
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                margin: EdgeInsets.only(right: R.sp(context, 10)),
                padding: EdgeInsets.symmetric(horizontal: R.sp(context, 16)),
                decoration: BoxDecoration(
                  color: isSelected ? kPrimaryColor : kGreyBg,
                  borderRadius: R.radius(context, 10),
                  border: Border.all(color: isSelected ? kPrimaryColor : kGrey200),
                ),
                child: Center(
                  child: cat == 'Favorite'
                      ? HeroIcon(
                    HeroIcons.heart,
                    size: R.sp(context, 16),
                    color: isSelected ? kWhite : kPrimaryColor,
                    style: isSelected ? HeroIconStyle.solid : HeroIconStyle.outline,
                  )
                      : Text(
                    _formatCategoryName(cat),
                    style: TextStyle(
                      color: isSelected ? kWhite : kBlack54,
                      fontWeight: FontWeight.w700,
                      fontSize: R.sp(context, 12),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildProductGrid(double w) {
    if (_isLoadingStream || _productsStream == null) return const Center(child: CircularProgressIndicator(color: kPrimaryColor));

    return StreamBuilder<QuerySnapshot>(
      stream: _productsStream,
      builder: (ctx, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: kPrimaryColor));

        // Check if there are no products at all (empty database)
        if (snap.data!.docs.isEmpty) {
          return _buildEmptyState();
        }

        final filtered = _filterAndSortProducts(List<QueryDocumentSnapshot>.from(snap.data!.docs));

        if (filtered.isEmpty) return Center(child: Text(context.tr('no_results'), style: const TextStyle(color: kBlack54)));


        return GridView.builder(
          padding: EdgeInsets.fromLTRB(R.sp(context, 16), R.sp(context, 8), R.sp(context, 16), R.sp(context, 100)),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: w > 600 ? 4 : 3,
            crossAxisSpacing: R.sp(context, 8),
            mainAxisSpacing: R.sp(context, 8),
            childAspectRatio: 0.92,
          ),
          itemCount: filtered.length,
          itemBuilder: (ctx, idx) {
            final doc = filtered[idx];
            final data = doc.data() as Map<String, dynamic>;
            return _buildProductCard(doc.id, data);
          },
        );
      },
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 80, height: 80,
              decoration: BoxDecoration(
                color: kPrimaryColor.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: const HeroIcon(HeroIcons.cube, size: 38, color: Color(0xffCC8758)),
            ),
            const SizedBox(height: 20),
            const Text(
              "No Products Yet",
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: kBlack87, fontFamily: 'NotoSans'),
            ),
            const SizedBox(height: 8),
            const Text(
              "Add your first product to start billing",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: kBlack54, fontFamily: 'Lato'),
            ),
            const SizedBox(height: 28),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.push(
                  context,
                  CupertinoPageRoute(builder: (_) => StockPage(uid: widget.uid, userEmail: widget.userEmail)),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kPrimaryColor,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text(
                  "Add Product",
                  style: TextStyle(color: kWhite, fontSize: 14, fontWeight: FontWeight.w700, fontFamily: 'NotoSans'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String formatCategory(String text) {
    if (text.isEmpty) return text;
    return text[0].toUpperCase() + text.substring(1).toLowerCase();
  }

  Widget _buildProductCard(String id, Map<String, dynamic> data) {
    final name = data['itemName'] ?? 'Unnamed';
    final price = (data['price'] ?? 0.0).toDouble();
    final stockEnabled = data['stockEnabled'] ?? false;
    final firestoreStock = (data['currentStock'] ?? 0.0).toDouble();
    final unit = data['stockUnit'] ?? '';
    final isFavorite = data['isFavorite'] ?? false;
    final isAnimating = _animatingProductId == id;
    final category = data['category'] ?? 'General';
    final lowStockAlert = (data['lowStockAlert'] ?? 0.0).toDouble();

    // Low stock color
    const Color lowStockColor = kOrange;

    // Expiry check
    final expiryDateStr = data['expiryDate'] as String?;
    bool isExpired = false;
    if (expiryDateStr != null && expiryDateStr.isNotEmpty) {
      try {
        final expiryDate = DateTime.parse(expiryDateStr);
        isExpired = expiryDate.isBefore(DateTime.now());
      } catch (_) {}
    }

    return Consumer<LocalStockService>(
      builder: (context, localStockService, child) {
        final baseStock = localStockService.hasStock(id)
            ? localStockService.getStock(id).toDouble()
            : firestoreStock;
        final stock = (baseStock - _reservedQuantityForProduct(id)).clamp(0.0, double.infinity);
        final isOutOfStock = stockEnabled && stock <= 0;
        final isLowStock =
            stockEnabled && lowStockAlert > 0 && stock > 0 && stock <= lowStockAlert;

        return GestureDetector(
          onTap: () {
            if (isExpired) {
              _showExpiredProductDialog(name);
              return;
            }
            if (isOutOfStock) {
              _showOutOfStockDialog(name);
              return;
            }
            if (price > 0) {
              _clearSearchBarKeepList();
              final cost = (data['costPrice'] ?? 0.0).toDouble();
              final taxes = _parseTaxesFromData(data);
              final String? taxName = data['taxName'] as String?;
              final double? taxPercentage =
                  data['taxPercentage'] != null ? (data['taxPercentage'] as num).toDouble() : null;
              final String? taxType = data['taxType'] as String?;
              final String? category = data['category'] as String?;

              // Only show weight dialog for kg unit items
              if (unit.toLowerCase() == 'kg' || unit.toLowerCase() == 'kilogram') {
                _showWeightInputDialog(
                  id,
                  name,
                  price,
                  cost,
                  stockEnabled,
                  stock,
                  taxName: taxName,
                  taxPercentage: taxPercentage,
                  taxType: taxType,
                  taxes: taxes,
                  category: category,
                );
              } else {
                // For non-kg items, add directly with quantity 1
                _addToCart(
                  id,
                  name,
                  price,
                  cost,
                  stockEnabled,
                  stock,
                  1.0,
                  taxName: taxName,
                  taxPercentage: taxPercentage,
                  taxType: taxType,
                  taxes: taxes,
                  category: category,
                );
              }
            }
          },
          child: Stack(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                padding: R.all(context, 8),
                decoration: BoxDecoration(
                  color: isExpired
                      ? Colors.black.withOpacity(0.05)
                      : isOutOfStock
                          ? kErrorColor.withOpacity(0.05)
                          : isLowStock
                              ? lowStockColor.withOpacity(0.05)
                              : (isAnimating ? kGoogleGreen.withOpacity(0.1) : kWhite),
                  borderRadius: R.radius(context, 12),
                  border: Border.all(
                    color: isExpired
                        ? Colors.black.withOpacity(0.5)
                        : isOutOfStock
                            ? kErrorColor.withOpacity(0.5)
                            : isLowStock
                                ? lowStockColor.withOpacity(0.5)
                                : (isAnimating ? kGoogleGreen : kGrey200),
                    width: isAnimating ? 2 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    /// NAME + FAVORITE
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: R.sp(context, 13),
                              height: 1.1,
                              color: kBlack87,
                            ),
                          ),
                        ),
                        if (isFavorite)
                          HeroIcon(
                            HeroIcons.heart,
                            color: kPrimaryColor,
                            size: R.sp(context, 13),
                            style: HeroIconStyle.outline,
                          ),
                      ],
                    ),

                    /// CATEGORY + PRICE + STOCK in bottom section
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                formatCategory(category),
                                style: TextStyle(
                                  fontSize: R.sp(context, 9),
                                  fontWeight: FontWeight.w700,
                                  color: kBlack54,
                                  letterSpacing: 0.3,
                                ),
                              ),
                              SizedBox(height: R.sp(context, 3)),
                              Text(
                                '$_currencySymbol${AmountFormatter.format(price)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: R.sp(context, 12),
                                  color: kPrimaryColor,
                                ),
                              ),
                              if (stockEnabled) ...[
                                SizedBox(height: R.sp(context, 2)),
                                Text(
                                  '${AmountFormatter.format(stock)} $unit',
                                  style: TextStyle(
                                    fontSize: R.sp(context, 8),
                                    fontWeight: FontWeight.w900,
                                    color: isOutOfStock
                                        ? kErrorColor
                                        : isLowStock
                                            ? lowStockColor
                                            : kGoogleGreen,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (isLowStock && !isOutOfStock)
                          HeroIcon(HeroIcons.exclamationTriangle, size: R.sp(context, 16), color: lowStockColor),
                      ],
                    ),
                  ],
                ),
              ),

              /// +1 animation
              if (isAnimating)
                Positioned.fill(
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey(_animationCounter),
                    tween: Tween(begin: 0.0, end: 1.0),
                    duration: const Duration(milliseconds: 800),
                    builder: (context, value, child) {
                      return Opacity(
                        opacity: 1 - value,
                        child: Transform.translate(
                          offset: Offset(0, -30 * value),
                          child: Transform.scale(
                            scale: 1 + (value * 0.5),
                            child: Center(
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                    horizontal: R.sp(context, 10), vertical: R.sp(context, 4)),
                                decoration: BoxDecoration(
                                  color: kOrange,
                                  borderRadius: R.radius(context, 20),
                                ),
                                child: Text(
                                  '+1',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: R.sp(context, 20),
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),

              /// LOW STOCK badge - bottom right
              if (isLowStock && !isOutOfStock)
                Positioned(
                  bottom: R.sp(context, 4),
                  right: R.sp(context, 4),
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: R.sp(context, 6), vertical: R.sp(context, 3)),
                    decoration: BoxDecoration(
                      color: lowStockColor,
                      borderRadius: R.radius(context, 6),
                    ),
                    child: Text(
                      'Low Stock',
                      style: TextStyle(
                        fontSize: R.sp(context, 7),
                        fontWeight: FontWeight.w900,
                        color: kWhite,
                      ),
                    ),
                  ),
                ),

              /// OUT OF STOCK badge - bottom right
              if (isOutOfStock)
                Positioned(
                  bottom: R.sp(context, 4),
                  right: R.sp(context, 4),
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: R.sp(context, 6), vertical: R.sp(context, 3)),
                    decoration: BoxDecoration(
                      color: kErrorColor,
                      borderRadius: R.radius(context, 6),
                    ),
                    child: Text(
                      'Out Of Stock',
                      style: TextStyle(
                        fontSize: R.sp(context, 7),
                        fontWeight: FontWeight.w900,
                        color: kWhite,
                      ),
                    ),
                  ),
                ),

              /// EXPIRED badge - bottom right
              if (isExpired)
                Positioned(
                  bottom: R.sp(context, 4),
                  right: R.sp(context, 4),
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: R.sp(context, 6), vertical: R.sp(context, 3)),
                    decoration: BoxDecoration(
                      color: Colors.black,
                      borderRadius: R.radius(context, 6),
                    ),
                    child: Text(
                      'Expired',
                      style: TextStyle(
                        fontSize: R.sp(context, 7),
                        fontWeight: FontWeight.w900,
                        color: kWhite,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }



  void _showExpiredProductDialog(String productName) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: R.radius(context, 16)),
        title: Row(
          children: [
            Container(
              padding: R.all(context, 8),
              decoration: BoxDecoration(
                color: kOrange.withOpacity(0.1),
                shape: BoxShape.circle,
              ),
              child: HeroIcon(HeroIcons.exclamationTriangle, color: kOrange, size: R.sp(context, 24)),
            ),
            SizedBox(width: R.sp(context, 12)),
            Expanded(
              child: Text(
                'Product Expired',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: R.sp(context, 18)),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              productName,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: R.sp(context, 16), color: kOrange),
            ),
            SizedBox(height: R.sp(context, 12)),
            Text(
              'This product has expired and cannot be added to the cart. Please update the product details or remove it from inventory.',
              style: TextStyle(color: kBlack54, fontSize: R.sp(context, 14)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }


  void _showOutOfStockDialog(String productName) {
    const Color outOfStockColor = Colors.black;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: outOfStockColor.withOpacity(0.1),
                shape: BoxShape.circle,
              ),
              child: const HeroIcon(HeroIcons.shoppingCart, color: outOfStockColor, size: 24),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Out of Stock',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              productName,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: outOfStockColor),
            ),
            const SizedBox(height: 12),
            const Text(
              'This product is currently out of stock and cannot be added to the cart. Please restock this item to continue selling.',
              style: TextStyle(color: kBlack54, fontSize: 14),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}
