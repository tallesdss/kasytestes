import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:testeney/core/config/features.dart';
import 'package:testeney/environments.dart';
import 'package:testeney/features/subscriptions/api/inapp_subscription_api.dart';
import 'package:testeney/features/subscriptions/api/stripe_backend_api.dart';
import 'package:testeney/features/subscriptions/api/stripe_payment_api.dart';
import 'package:testeney/features/subscriptions/api/subscription_payment_api.dart';

/// Selects the subscription payment provider per platform × enabled feature:
/// - web  + Stripe module  -> [StripePaymentApi]
/// - mobile + RevenueCat   -> [RevenueCatPaymentApi]
///
/// The CLI regenerates this file to match the modules a project enabled, so a
/// web-only Stripe app never references RevenueCat (and vice-versa).
final inAppSubscriptionApiProvider = Provider<SubscriptionPaymentApi>((ref) {
  if (kIsWeb && withStripe) {
    return StripePaymentApi(backend: ref.read(stripeBackendApiProvider));
  }
  return RevenueCatPaymentApi(environment: ref.read(environmentProvider));
});
