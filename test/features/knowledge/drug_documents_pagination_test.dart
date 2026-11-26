import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/network/api_client.dart';
import 'package:lima/core/network/remote_api_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final failSecondPage in [false, true]) {
    test('loads the documents catalogue only if all pages succeed '
        '(second page fails: $failSecondPage)', () async {
      SharedPreferences.setMockInitialValues({});
      final client = ApiClient(await SharedPreferences.getInstance());
      addTearDown(client.dio.close);
      final pages = <int>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final page = options.queryParameters['page'] as int;
            pages.add(page);
            if (page == 2 && failSecondPage) {
              handler.reject(DioException(requestOptions: options));
              return;
            }
            handler.resolve(
              Response(
                requestOptions: options,
                data: {
                  'page': {'has_next_page': page == 1},
                  'result': [
                    {
                      'drug': {'id': 132},
                      'documents': [
                        {
                          'title': page == 1 ? 'лифлета' : 'презентация',
                          'file_uid': 'fixture-$page',
                        },
                      ],
                    },
                  ],
                },
              ),
            );
          },
        ),
      );

      final request = RemoteApiService(client).getDrugDocuments(companyId: 1);
      if (failSecondPage) {
        await expectLater(request, throwsA(isA<DioException>()));
      } else {
        final result = await request;
        expect(result.counts[132], 2);
        expect(result.materials.map((row) => row['title']), [
          'лифлета',
          'презентация',
        ]);
      }
      expect(pages, [1, 2]);
    });
  }
}
