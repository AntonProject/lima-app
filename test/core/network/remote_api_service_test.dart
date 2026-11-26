import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/models/local_visit.dart';
import 'package:lima/core/network/api_client.dart';
import 'package:lima/core/network/remote_api_service.dart';
import 'package:lima/core/services/specification_export_service.dart';
import 'package:lima/features/visits/domain/use_cases/build_pharmacy_order_lines.dart';
import 'package:lima/features/visits/providers/specification_document_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'loads booking terms, prepayment flag and LPU contracts separately',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final api = ApiClient(preferences);
      final requestedPaths = <String>[];
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestedPaths.add(options.path);
            final Object data = switch (options.path) {
              '/Markups/short' => [
                {
                  'id': 22,
                  'company_id': 2,
                  'prepayment_percent': 50,
                  'retail': true,
                  'wholesaler': false,
                },
                {
                  'id': 30,
                  'company_id': 3,
                  'prepayment_percent': 100,
                  'retail': true,
                  'wholesaler': true,
                },
              ],
              '/Global' => [
                {'key': 'behavior.prepayment.percent.enable', 'value': false},
              ],
              '/Contracts/client/312100557' => [
                {'id': 91, 'contract_number': 'SIRIUS-91'},
              ],
              _ => const <Object>[],
            };
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: data,
              ),
            );
          },
        ),
      );
      final remote = RemoteApiService(api);

      final terms = await remote.getOrderTermOptions(companyId: 2);
      final prepaymentEnabled = await remote.getPrepaymentFeatureFlag();
      final contracts = await remote.getClientContracts(312100557);

      expect(terms.map((term) => term.marginId), [22]);
      expect(terms.single.supportsBuyer(false), isTrue);
      expect(terms.single.supportsBuyer(true), isFalse);
      expect(prepaymentEnabled, isFalse);
      expect(contracts.single.id, 91);
      expect(contracts.single.number, 'SIRIUS-91');
      expect(requestedPaths, [
        '/Markups/short',
        '/Global',
        '/Contracts/client/312100557',
      ]);
    },
  );

  test(
    'pushes a group LPU visit with doctor_ids when doctor_id is empty',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final api = ApiClient(preferences);
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: {'ok': true},
            ),
          ),
        ),
      );

      final visit = LocalVisit(
        orgId: 45,
        orgName: 'Клиника',
        doctorId: null,
        visitType: 'lpu',
        status: 'completed',
        createdAt: DateTime.utc(2026, 11, 25, 10),
        updatedAt: DateTime.utc(2026, 11, 25, 11),
        rawJson: jsonEncode({
          'doctor_ids': [12, 13],
          'visit_format_id': 3,
        }),
      );

      final result = await RemoteApiService(api).pushUnsyncedVisitDebug(visit);
      final request = result['request'] as Map<String, dynamic>;

      expect(request['doctor_ids'], [12, 13]);
      expect(request['visit_format_id'], 3);
    },
  );

  test(
    'planned visit API preserves nullable format and empty doctors',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final api = ApiClient(preferences);
      Map<String, dynamic>? requestBody;
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestBody = Map<String, dynamic>.from(options.data as Map);
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {'id': 123},
              ),
            );
          },
        ),
      );

      await RemoteApiService(api).pushPlannedVisit(
        organizationId: 4201,
        doctorIds: const [],
        visitFormatId: null,
        startDate: DateTime(2026, 11, 25),
      );

      expect(requestBody?['organization_id'], 4201);
      expect(requestBody?['doctor_ids'], isEmpty);
      expect(requestBody?['visit_format_id'], isNull);
    },
  );

  test(
    'does not treat an explicit 200 rejection as an accepted visit',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final api = ApiClient(preferences);
      var requestCount = 0;
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestCount++;
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {'success': false, 'message': 'Rejected by validation'},
              ),
            );
          },
        ),
      );

      final error = await RemoteApiService(api)
          .createOrderVisitDebug(
            orderUserId: 992,
            organizationId: 458,
            marginId: 22,
            isWholesaler: false,
            pricesAlreadyCalculated: true,
            drugs: const [
              {
                'income_detailing_id': 2108,
                'drug_id': 132,
                'package': 1,
                'sale_price': 120000,
              },
            ],
          )
          .then<Object?>((_) => null, onError: (Object value) => value);

      expect(error, isA<RemotePushException>());
      final rejected = error as RemotePushException;
      expect(rejected.displayMessage, 'Rejected by validation');
      expect(rejected.isValidationFailure, isTrue);
      expect(requestCount, 1);
    },
  );

  test(
    'calculates the selected margin before adding a pharmacy order',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final api = ApiClient(preferences);
      final paths = <String>[];
      Map<String, dynamic>? pricingRequest;
      Map<String, dynamic>? visitRequest;
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            paths.add(options.path);
            if (options.path.toLowerCase().endsWith('/pricing/calculate')) {
              pricingRequest = Map<String, dynamic>.from(options.data as Map);
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'margin_percent': 20,
                    'prices': [
                      {
                        'income_detailing_id': 2108,
                        'drug_id': 132,
                        'sale_price': 67200,
                        'sale_price_without_nds': 60000,
                      },
                    ],
                  },
                ),
              );
              return;
            }
            visitRequest = Map<String, dynamic>.from(options.data as Map);
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {'visit_id': 105814},
              ),
            );
          },
        ),
      );

      await RemoteApiService(api).createOrderVisitDebug(
        orderUserId: 992,
        organizationId: 458,
        marginId: 22,
        isWholesaler: false,
        drugs: const [
          {
            'income_detailing_id': 2108,
            'drug_id': 132,
            'pricing_drug_id': 2666,
            'package': 1,
            'sale_price': 61600,
          },
        ],
      );

      expect(paths, ['/pricing/calculate', '/Visits/add']);
      expect(pricingRequest?['margin_id'], 22);
      expect((pricingRequest?['calculate_sale_price_details'] as List).single, {
        'income_detail_id': 2108,
        'drug_id': 2666,
        'package': 1,
      });
      expect((visitRequest?['drugs'] as List).single['sale_price'], 67200);
      expect((visitRequest?['drugs'] as List).single['drug_id'], 132);
    },
  );

  test('requests a pharmacy specification with the web visit type', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final api = ApiClient(preferences);
    Map<String, dynamic>? requestBody;
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requestBody = Map<String, dynamic>.from(options.data as Map);
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: [0x50, 0x4b],
            ),
          );
        },
      ),
    );

    await SpecificationDocumentSource(RemoteApiService(api)).forDraft(
      organizationId: 18,
      organizationName: 'Аптека',
      marginId: 7,
      paymentVariantId: 3,
      isWholesaler: false,
      lines: const [
        PharmacyOrderLine(
          incomeDetailingId: 29,
          drugId: 42,
          drugName: 'Препарат',
          quantity: 2,
          salePrice: 120000,
          salePriceWithoutNds: 107142.86,
        ),
      ],
      format: SpecificationFormat.xlsx,
      contractId: 9,
    );

    expect(requestBody?['visit_type'], 1);
    expect(requestBody?['organization_id'], 18);
    expect(requestBody?['margin_id'], 7);
    expect(requestBody?['payment_variant_id'], 3);
    expect(requestBody?['contract_id'], 9);
    expect((requestBody?['drugs'] as List).single['drug_id'], 42);
  });

  test('saves order rating with the web contract fields', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final api = ApiClient(preferences);
    Map<String, dynamic>? requestBody;
    String? requestPath;
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requestPath = options.path;
          requestBody = Map<String, dynamic>.from(options.data as Map);
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: {'ok': true},
            ),
          );
        },
      ),
    );

    await RemoteApiService(api).rateOrderVisit(
      visitId: 105277,
      efficiencyOfWork: 4,
      operatorPoliteness: 5,
      deliverySpeed: 3,
      comment: 'Хорошо',
    );

    expect(requestPath, '/Visits/rating');
    expect(requestBody, {
      'visit_id': 105277,
      'efficiency_of_work': 4,
      'operator_politeness': 5,
      'delivery_speed': 3,
      'comment': 'Хорошо',
    });
  });

  test(
    'retries a local order with its contract in pricing and visit requests',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final api = ApiClient(preferences);
      final paths = <String>[];
      Map<String, dynamic>? pricingRequest;
      Map<String, dynamic>? visitRequest;
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            paths.add(options.path);
            final body = Map<String, dynamic>.from(options.data as Map);
            if (options.path.toLowerCase().endsWith('/pricing/calculate')) {
              pricingRequest = body;
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'prices': [
                      {
                        'income_detailing_id': 29,
                        'drug_id': 42,
                        'sale_price': 144000,
                      },
                    ],
                  },
                ),
              );
              return;
            }
            visitRequest = body;
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {'visit_id': 105278},
              ),
            );
          },
        ),
      );

      final visit = LocalVisit(
        orgId: 18,
        orgName: 'Аптека',
        visitType: 'order',
        status: 'pending',
        createdAt: DateTime.utc(2026, 11, 26, 10),
        updatedAt: DateTime.utc(2026, 11, 26, 10),
        rawJson: jsonEncode({
          'company_id': 7,
          'payment_variant_id': 3,
          'margin_id': 22,
          'prepayment_percent': 50,
          'is_wholesaler': false,
          'contract_id': 91,
          'drugs': [
            {
              'income_detailing_id': 29,
              'drug_id': 42,
              'package': 2,
              'sale_price': 120000,
            },
          ],
        }),
      );

      await RemoteApiService(api).pushUnsyncedVisitDebug(visit);

      expect(paths, ['/pricing/calculate', '/Visits/add']);
      expect(pricingRequest?['margin_id'], 22);
      expect(pricingRequest?['contract_id'], 91);
      expect(visitRequest?['contract_id'], 91);
      expect((visitRequest?['drugs'] as List).single['sale_price'], 144000);
    },
  );

  test(
    'resubmits a historical pharmacy order with its source visit ID',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final api = ApiClient(preferences);
      Map<String, dynamic>? requestBody;
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestBody = Map<String, dynamic>.from(options.data as Map);
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {'visit_id': 105277},
              ),
            );
          },
        ),
      );

      await RemoteApiService(api).createOrderVisitDebug(
        orderUserId: 7,
        organizationId: 458,
        visitId: 105277,
        paymentVariantId: 1,
        marginId: 22,
        prepaymentPercent: 50,
        isWholesaler: false,
        drugs: const [
          {
            'income_detailing_id': 2108,
            'drug_id': 132,
            'package': 1,
            'sale_price': 100,
          },
        ],
        pricesAlreadyCalculated: true,
      );

      expect(requestBody?['visit_id'], 105277);
      expect(requestBody?['organization_id'], 458);
    },
  );

  test('loads order status events from the web tracker endpoint', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final api = ApiClient(preferences);
    String? requestPath;
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requestPath = options.path;
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: [
                {'order_status_name': 'Подтверждён', 'comment': 'Принят'},
              ],
            ),
          );
        },
      ),
    );

    final events = await RemoteApiService(api).getOrderStatusTracker(105277);

    expect(requestPath, '/orders/105277/status-tracker');
    expect(events.single['order_status_name'], 'Подтверждён');
  });

  test('keeps each stock lot for the same drug binding', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final api = ApiClient(preferences);
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: 200,
            data: [
              {
                'income_detailing_id': 701,
                'sale_price': 100,
                'remains_amount': 5,
                'drug': {'id': 7, 'drug_id': 70, 'name': 'Drug'},
              },
              {
                'income_detailing_id': 702,
                'sale_price': 120,
                'remains_amount': 8,
                'drug': {'id': 7, 'drug_id': 70, 'name': 'Drug'},
              },
              {
                'income_detailing_id': 801,
                'sale_price': 140,
                'remains_amount': 0,
                'actual_balance': 12,
                'drug': {'id': 8, 'drug_id': 80, 'name': 'Another drug'},
              },
            ],
          ),
        ),
      ),
    );

    final drugs = await RemoteApiService(
      api,
    ).getStockPriceListDrugs(organizationId: 458);

    expect(drugs, hasLength(3));
    expect(drugs.map((drug) => drug.currentStockId), [701, 702, 801]);
    expect(drugs.map((drug) => drug.price), [100, 120, 140]);
    expect(drugs.last.stock, 12);
  });
}
