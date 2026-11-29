import 'dart:async';
import 'dart:io' show Platform;

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart' as iap;
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'entitlements_service.dart';
import 'feature_flags_service.dart';
import '../utils/app_log.dart';

class ProductDetails {
  final String id;
  final String title;
  final String description;
  final String price;

  ProductDetails({
    required this.id,
    required this.title,
    required this.description,
    required this.price,
  });
}

class _IapProductSpec {
  final String tier;
  final String billingPeriod;
  const _IapProductSpec(this.tier, this.billingPeriod);
}

class PremiumService extends ChangeNotifier {
  static const String _premiumStatusKey = 'premium_status';
  static const String _subscriptionTierKey = 'subscription_tier';
  static const String _vehicleLimitKey = 'vehicle_limit';

  // Apple/Google require choosing these product-id strings when creating
  // each subscription in App Store Connect / Play Console (unlike Stripe,
  // which generates its own price ids) — must match exactly. Mirrored
  // server-side in packages/functions/src/billing.provider.ts's
  // IAP_PRODUCT_CATALOG, which is the trusted source for tier/billingPeriod
  // on verification.
  static const Map<String, _IapProductSpec> _iosProductCatalog = {
    'PRO_iOS_MONTH': _IapProductSpec('pro', 'monthly'),
    'PRO_iOS_ANNUAL': _IapProductSpec('pro', 'annual'),
    'PREMIUM_iOS_MONTH': _IapProductSpec('premium', 'monthly'),
    'PREMIUM_iOS_ANNUAL': _IapProductSpec('premium', 'annual'),
  };
  static const Map<String, _IapProductSpec> _androidProductCatalog = {
    'pro_android_month': _IapProductSpec('pro', 'monthly'),
    'pro_android_annual': _IapProductSpec('pro', 'annual'),
    'premium_android_month': _IapProductSpec('premium', 'monthly'),
    'premium_android_annual': _IapProductSpec('premium', 'annual'),
  };
  static final Map<String, _IapProductSpec> _productCatalog = Platform.isAndroid
      ? _androidProductCatalog
      : _iosProductCatalog;

  // Shown until the live StoreKit/Play Billing query resolves; matches the
  // canonical prices in packages/web/src/shared/featureFlags.ts's
  // TIER_PRICING.
  static const Map<String, String> _iosPlaceholderPrices = {
    'PRO_iOS_MONTH': '\$2.99/mo',
    'PRO_iOS_ANNUAL': '\$29.99/yr',
    'PREMIUM_iOS_MONTH': '\$6.99/mo',
    'PREMIUM_iOS_ANNUAL': '\$69.99/yr',
  };
  static const Map<String, String> _androidPlaceholderPrices = {
    'pro_android_month': '\$2.99/mo',
    'pro_android_annual': '\$29.99/yr',
    'premium_android_month': '\$6.99/mo',
    'premium_android_annual': '\$69.99/yr',
  };
  static final Map<String, String> _placeholderPrices = Platform.isAndroid
      ? _androidPlaceholderPrices
      : _iosPlaceholderPrices;

  bool _isPremium = false;
  bool _isLoading = false;
  String _subscriptionTier = FeatureFlagsService.freeTier;
  int _vehicleLimit = FeatureFlagsService.getVehicleLimit(
    FeatureFlagsService.freeTier,
  );
  Map<String, bool> _featureEntitlements =
      FeatureFlagsService.getFeaturesForTier(FeatureFlagsService.freeTier);
  final FirebaseFunctions _functions = FirebaseFunctions.instance;
  final EntitlementsService _entitlementsService = EntitlementsService();
  final Map<String, iap.ProductDetails> _storeProducts = {};
  final Map<String, ProductDetails> _products = {};
  StreamSubscription<List<iap.PurchaseDetails>>? _purchaseSubscription;
  String? _lastSyncedUid;

  bool get isPremium => _isPremium;
  bool get isLoading => _isLoading;
  String get subscriptionTier => _subscriptionTier;
  int get vehicleLimit => _vehicleLimit;
  Map<String, bool> get featureEntitlements =>
      Map<String, bool>.from(_featureEntitlements);

  ProductDetails? productFor(String tier, String billingPeriod) {
    final productId = _productIdFor(tier, billingPeriod);
    return productId == null ? null : _products[productId];
  }

  String? _productIdFor(String tier, String billingPeriod) {
    for (final entry in _productCatalog.entries) {
      if (entry.value.tier == tier &&
          entry.value.billingPeriod == billingPeriod) {
        return entry.key;
      }
    }
    return null;
  }

  PremiumService() {
    _initialize();
  }

  Future<void> _initialize() async {
    await _loadPremiumStatus();
    await _initializeInAppPurchase();
    // Backend entitlement calls are triggered from syncForAuthUser once
    // AuthService resolves the current signed-in user.
  }

  Future<void> refreshEntitlementsForCurrentUser() async {
    await _refreshEntitlementsFromBackend();
    await _refreshPremiumStatusFromBackend();
  }

  Future<void> syncForAuthUser(String? uid) async {
    if (uid == _lastSyncedUid) {
      return;
    }

    _lastSyncedUid = uid;
    if (uid == null || uid.isEmpty) {
      await _saveEntitlements(
        tier: FeatureFlagsService.freeTier,
        vehicleLimit: FeatureFlagsService.getVehicleLimit(
          FeatureFlagsService.freeTier,
        ),
        features: FeatureFlagsService.getFeaturesForTier(
          FeatureFlagsService.freeTier,
        ),
      );
      return;
    }

    await refreshEntitlementsForCurrentUser();
  }

  Future<void> _loadPremiumStatus() async {
    final prefs = await SharedPreferences.getInstance();
    _isPremium = prefs.getBool(_premiumStatusKey) ?? false;
    _subscriptionTier = FeatureFlagsService.normalizeTier(
      prefs.getString(_subscriptionTierKey),
    );
    _vehicleLimit =
        prefs.getInt(_vehicleLimitKey) ??
        FeatureFlagsService.getVehicleLimit(_subscriptionTier);
    _featureEntitlements = FeatureFlagsService.getFeaturesForTier(
      _subscriptionTier,
    );

    for (final entry in _productCatalog.entries) {
      _products[entry.key] = ProductDetails(
        id: entry.key,
        title: entry.value.tier == 'pro' ? 'Pro' : 'Premium Ad-Free',
        description: entry.value.tier == 'pro'
            ? 'Plan and coordinate'
            : 'Remove ads and unlock premium features',
        price: _placeholderPrices[entry.key]!,
      );
    }
    notifyListeners();
  }

  Future<void> _savePremiumStatus(bool status) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_premiumStatusKey, status);
    _isPremium = status;
    notifyListeners();
  }

  Future<void> _saveEntitlements({
    required String tier,
    required int vehicleLimit,
    required Map<String, bool> features,
  }) async {
    final normalizedTier = FeatureFlagsService.normalizeTier(tier);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_subscriptionTierKey, normalizedTier);
    await prefs.setInt(_vehicleLimitKey, vehicleLimit);

    _subscriptionTier = normalizedTier;
    _vehicleLimit = vehicleLimit;
    _featureEntitlements = Map<String, bool>.from(features);
    _isPremium =
        normalizedTier == FeatureFlagsService.premiumTier ||
        normalizedTier == FeatureFlagsService.enterpriseTier;
    await prefs.setBool(_premiumStatusKey, _isPremium);
    notifyListeners();
  }

  Future<void> _refreshEntitlementsFromBackend() async {
    try {
      final bootstrapData = await _entitlementsService
          .bootstrapEnterpriseContext();
      final bootstrapOrgId = (bootstrapData['orgId'] ?? '').toString();
      final entitlements = await _entitlementsService.getEffectiveEntitlements(
        orgId: bootstrapOrgId,
      );

      final tier = FeatureFlagsService.normalizeTier(
        (entitlements['tier'] ?? FeatureFlagsService.freeTier).toString(),
      );
      final vehicleLimit =
          (entitlements['vehicleLimit'] as num?)?.toInt() ??
          FeatureFlagsService.getVehicleLimit(tier);
      final backendFeatures = Map<String, bool>.from(
        (entitlements['features'] as Map? ?? const <String, dynamic>{}).map(
          (key, value) => MapEntry(key.toString(), value == true),
        ),
      );
      final features = {
        ...FeatureFlagsService.getFeaturesForTier(tier),
        ...backendFeatures,
      };

      await _saveEntitlements(
        tier: tier,
        vehicleLimit: vehicleLimit,
        features: features,
      );
    } catch (error) {
      AppLog.e('Entitlement resolution failed', error);
      // Keep mobile functional when entitlement callables are unavailable —
      // do nothing further. _subscriptionTier/_vehicleLimit/_featureEntitlements
      // already hold the last-known-good values (loaded from SharedPreferences
      // at startup, kept current by every prior successful _saveEntitlements
      // call), so there's nothing to re-derive here. Re-deriving from the
      // legacy premium-only _isPremium boolean would incorrectly collapse a
      // Pro subscriber to free on a transient network error.
      notifyListeners();
    }
  }

  Future<void> _initializeInAppPurchase() async {
    if (!Platform.isAndroid) {
      // in_app_purchase_storekit defaults to StoreKit2, whose signed
      // transaction JWS goes into verificationData.serverVerificationData --
      // but our backend's verifyAppleReceipt (premium.provider.ts) verifies
      // against Apple's legacy /verifyReceipt endpoint, which only accepts
      // the classic base64 App Store receipt, not a JWS. That mismatch made
      // every purchase verification fail server-side (confirmed via prod
      // Cloud Function logs during the build 1309 App Review recording:
      // every verifyPremiumPurchase call returned 400). Forcing StoreKit1
      // here makes serverVerificationData carry the classic receipt the
      // backend already expects. This must run before the first access to
      // InAppPurchase.instance below, since that's what triggers
      // InAppPurchaseStoreKitPlatform.registerPlatform() and locks in
      // whichever StoreKit version is selected at that point.
      await InAppPurchaseStoreKitPlatform.enableStoreKit1();
    }

    final available = await iap.InAppPurchase.instance.isAvailable();
    if (!available) {
      AppLog.d('In-app purchase not available');
      return;
    }

    final response = await iap.InAppPurchase.instance.queryProductDetails(
      _productCatalog.keys.toSet(),
    );

    if (response.notFoundIDs.isNotEmpty) {
      AppLog.d(
        'IAP products not found in App Store Connect: ${response.notFoundIDs}',
      );
    }

    if (response.productDetails.isNotEmpty) {
      for (final storeProduct in response.productDetails) {
        _storeProducts[storeProduct.id] = storeProduct;
        _products[storeProduct.id] = ProductDetails(
          id: storeProduct.id,
          title: storeProduct.title,
          description: storeProduct.description,
          price: storeProduct.price,
        );
      }
      notifyListeners();
    }

    _purchaseSubscription?.cancel();
    _purchaseSubscription = iap.InAppPurchase.instance.purchaseStream.listen(
      _listenToPurchaseUpdated,
      onError: (error) {
        AppLog.e('Purchase stream error', error);
        _isLoading = false;
        notifyListeners();
      },
    );
  }

  Future<void> _listenToPurchaseUpdated(
    List<iap.PurchaseDetails> purchaseDetailsList,
  ) async {
    for (final purchaseDetails in purchaseDetailsList) {
      if (!_productCatalog.containsKey(purchaseDetails.productID)) continue;

      if (purchaseDetails.status == iap.PurchaseStatus.pending) {
        _isLoading = true;
        notifyListeners();
        continue;
      }

      // Whether it's safe to complete (consume) this StoreKit transaction.
      // A definitive outcome (delivered, or the backend explicitly said
      // not entitled) should be completed. A transient failure (network,
      // function timeout) must NOT be completed, so the transaction stays
      // pending and StoreKit redelivers it for another verification
      // attempt instead of the purchase silently vanishing.
      var canComplete = true;

      if (purchaseDetails.status == iap.PurchaseStatus.error) {
        AppLog.d('Purchase error: ${purchaseDetails.error}');
        _isLoading = false;
        notifyListeners();
      } else if (purchaseDetails.status == iap.PurchaseStatus.purchased ||
          purchaseDetails.status == iap.PurchaseStatus.restored) {
        // in_app_purchase_storekit's StoreKit2 wrapper falls back to an
        // empty string (`receiptData ?? ''`) when Apple's signed
        // transaction JWS isn't populated yet -- a known StoreKit2 timing
        // edge case, not a real rejection. Sending that empty string to
        // verifyPremiumPurchase gets a definitive invalid-argument 400,
        // which the block below (correctly, for a REAL bad receipt) treats
        // as non-retryable and completes the transaction -- permanently
        // consuming a real purchase with zero entitlement and no way to
        // retry. Treat empty verification data as transient instead, so
        // StoreKit keeps the transaction pending and redelivers it once
        // the JWS is actually available.
        if (purchaseDetails.verificationData.serverVerificationData.isEmpty) {
          canComplete = false;
          _isLoading = false;
          notifyListeners();
          AppLog.d(
            'Purchase has no verification data yet, will retry: '
            '${purchaseDetails.productID}',
          );
        } else {
          try {
            final verified = await _verifyPurchaseWithBackend(
              purchaseDetails,
            );
            if (verified) {
              await _deliverProduct();
            } else {
              _isLoading = false;
              notifyListeners();
              AppLog.d('Purchase verification failed: not entitled');
            }
          } catch (error) {
            // Transient failure (network, function error/timeout) -- leave
            // the transaction pending so it retries instead of being lost.
            canComplete = false;
            _isLoading = false;
            notifyListeners();
            AppLog.e('Purchase verification failed, will retry', error);
          }
        }
      }

      if (canComplete && purchaseDetails.pendingCompletePurchase) {
        iap.InAppPurchase.instance.completePurchase(purchaseDetails);
      }
    }
  }

  // verifyPremiumPurchase (vehicle-vitals-functions) only ever throws these
  // three HttpsError codes for a definitive, non-retryable rejection
  // (bad/duplicate receipt, unsupported product, receipt already claimed
  // by another account) -- retrying the same receipt would fail the same
  // way forever. Any other code (network, timeout, an unstructured
  // "internal" error from an unexpected exception) is a real transient
  // failure and must NOT be treated as a final answer.
  static const _definitiveRejectionCodes = {
    'invalid-argument',
    'failed-precondition',
    'permission-denied',
  };

  /// Returns true if the backend confirmed the purchase and granted
  /// premium, false if the backend gave a definitive "not entitled"
  /// answer. Throws on a transient failure (network/function error) so
  /// the caller can leave the StoreKit transaction pending for retry
  /// instead of treating it as a final, non-retryable outcome.
  Future<bool> _verifyPurchaseWithBackend(
    iap.PurchaseDetails purchaseDetails,
  ) async {
    final normalizedSource = _normalizePurchaseSource(
      purchaseDetails.verificationData.source,
    );
    final callable = _functions.httpsCallable('verifyPremiumPurchase');
    final Map<String, dynamic> data;
    try {
      final response = await callable.call({
        'productId': purchaseDetails.productID,
        'purchaseId': purchaseDetails.purchaseID,
        'verificationData':
            purchaseDetails.verificationData.serverVerificationData,
        'source': normalizedSource,
      });
      data = Map<String, dynamic>.from(response.data as Map? ?? {});
    } on FirebaseFunctionsException catch (error) {
      if (_definitiveRejectionCodes.contains(error.code)) {
        AppLog.d('Purchase definitively rejected: ${error.code}');
        return false;
      }
      rethrow;
    }
    if (data['success'] != true) return false;

    final entitlement = Map<String, dynamic>.from(
      data['entitlement'] as Map? ?? <String, dynamic>{},
    );
    return entitlement['premium'] == true;
  }

  String _normalizePurchaseSource(String source) {
    final normalized = source.trim().toLowerCase();

    if (normalized == 'google_play' ||
        normalized == 'playstore' ||
        normalized == 'play_store') {
      return 'play_store';
    }

    if (normalized == 'apple_app_store' ||
        normalized == 'appstore' ||
        normalized == 'app_store') {
      return 'app_store';
    }

    return normalized.isEmpty ? 'unknown' : normalized;
  }

  Future<void> _refreshPremiumStatusFromBackend() async {
    try {
      final callable = _functions.httpsCallable('getPremiumEntitlement');
      final response = await callable.call();
      final data = Map<String, dynamic>.from(response.data as Map? ?? {});
      if (data['success'] != true) return;

      final entitlement = Map<String, dynamic>.from(
        data['entitlement'] as Map? ?? <String, dynamic>{},
      );
      final backendPremium = entitlement['premium'] == true;

      if (backendPremium != _isPremium) {
        await _savePremiumStatus(backendPremium);
      }

      await _refreshEntitlementsFromBackend();
    } on FirebaseFunctionsException catch (error) {
      AppLog.d('Entitlement refresh function error: ${error.message}');
    } catch (error) {
      AppLog.e('Entitlement refresh failed', error);
    }
  }

  Future<void> _deliverProduct() async {
    await _savePremiumStatus(true);
    await _refreshEntitlementsFromBackend();
    _isLoading = false;
    notifyListeners();
  }

  Future<void> purchase(String tier, String billingPeriod) async {
    final productId = _productIdFor(tier, billingPeriod);
    final product = productId == null ? null : _storeProducts[productId];
    if (product == null) {
      throw Exception('$tier ($billingPeriod) product is not available');
    }

    _isLoading = true;
    notifyListeners();

    final purchaseParam = iap.PurchaseParam(productDetails: product);
    final launched = await iap.InAppPurchase.instance.buyNonConsumable(
      purchaseParam: purchaseParam,
    );

    if (!launched) {
      _isLoading = false;
      notifyListeners();
      throw Exception('Unable to start $tier purchase');
    }
  }

  Future<void> restorePurchases() async {
    _isLoading = true;
    notifyListeners();
    await iap.InAppPurchase.instance.restorePurchases();
    _isLoading = false;
    notifyListeners();
  }

  bool shouldShowAds() {
    return !(_featureEntitlements['ad_free'] ?? false);
  }

  bool canAccessFeature(String featureName) {
    if (_featureEntitlements.containsKey(featureName)) {
      return _featureEntitlements[featureName] ?? false;
    }

    return FeatureFlagsService.isFeatureEnabled(featureName, _subscriptionTier);
  }

  Map<String, bool> getPremiumFeatures() {
    return {
      'adFree': canAccessFeature('ad_free'),
      'advancedAnalytics': canAccessFeature('ai_analysis'),
      'unlimitedExports': canAccessFeature('pdf_export'),
      'prioritySupport': canAccessFeature('priority_support'),
    };
  }

  @override
  void dispose() {
    _purchaseSubscription?.cancel();
    super.dispose();
  }
}
