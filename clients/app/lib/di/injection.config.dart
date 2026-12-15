// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format width=80

// **************************************************************************
// InjectableConfigGenerator
// **************************************************************************

// ignore_for_file: type=lint
// coverage:ignore-file

// ignore_for_file: no_leading_underscores_for_library_prefixes

import 'package:alteri_one_app/data/app_event_bus.dart' as _i39;
import 'package:alteri_one_app/data/approvals_repository.dart' as _i955;
import 'package:alteri_one_app/data/chat_repository.dart' as _i1062;
import 'package:alteri_one_app/data/connection_repository.dart' as _i162;
import 'package:alteri_one_app/data/doctor_repository.dart' as _i549;
import 'package:alteri_one_app/data/extensions_repository.dart' as _i346;
import 'package:alteri_one_app/data/runs_repository.dart' as _i216;
import 'package:alteri_one_app/data/triggers_repository.dart' as _i612;
import 'package:alteri_one_app/di/app_client_module.dart' as _i290;
import 'package:alteri_one_app/domain/app_config.dart' as _i686;
import 'package:alteri_one_app/presentation/approvals/approvals_bloc.dart'
    as _i211;
import 'package:alteri_one_app/presentation/chat/chat_bloc.dart' as _i437;
import 'package:alteri_one_app/presentation/connection/connection_cubit.dart'
    as _i210;
import 'package:alteri_one_app/presentation/diagnostics/diagnostics_cubit.dart'
    as _i416;
import 'package:alteri_one_app/presentation/extensions/extensions_cubit.dart'
    as _i578;
import 'package:alteri_one_app/presentation/runs/runs_bloc.dart' as _i341;
import 'package:alteri_one_app/presentation/triggers/triggers_cubit.dart'
    as _i614;
import 'package:alteri_one_client/alteri_one_client.dart' as _i1042;
import 'package:get_it/get_it.dart' as _i174;
import 'package:injectable/injectable.dart' as _i526;

extension GetItInjectableX on _i174.GetIt {
  // initializes the registration of main-scope dependencies inside of GetIt
  _i174.GetIt init({
    String? environment,
    _i526.EnvironmentFilter? environmentFilter,
  }) {
    final gh = _i526.GetItHelper(this, environment, environmentFilter);
    final appClientModule = _$AppClientModule();
    gh.lazySingleton<_i39.AppEventBus>(() => _i39.AppEventBus());
    gh.lazySingleton<_i1042.AlteriOneClient>(
      () => appClientModule.alteriOneClient(gh<_i686.AppConfig>()),
    );
    gh.lazySingleton<_i549.DoctorRepository>(
      () => _i549.ApiDoctorRepository(gh<_i1042.AlteriOneClient>()),
    );
    gh.lazySingleton<_i162.ConnectionRepository>(
      () => _i162.ApiConnectionRepository(
        gh<_i1042.AlteriOneClient>(),
        gh<_i686.AppConfig>(),
      ),
    );
    gh.lazySingleton<_i416.DiagnosticsCubit>(
      () => _i416.DiagnosticsCubit(gh<_i549.DoctorRepository>()),
    );
    gh.lazySingleton<_i216.RunsRepository>(
      () => _i216.ApiRunsRepository(gh<_i1042.AlteriOneClient>()),
    );
    gh.lazySingleton<_i955.ApprovalsRepository>(
      () => _i955.ApiApprovalsRepository(gh<_i1042.AlteriOneClient>()),
    );
    gh.lazySingleton<_i346.ExtensionsRepository>(
      () => _i346.ApiExtensionsRepository(gh<_i1042.AlteriOneClient>()),
    );
    gh.lazySingleton<_i612.TriggersRepository>(
      () => _i612.ApiTriggersRepository(gh<_i1042.AlteriOneClient>()),
    );
    gh.lazySingleton<_i1062.ChatRepository>(
      () => _i1062.ApiChatRepository(gh<_i1042.AlteriOneClient>()),
    );
    gh.lazySingleton<_i578.ExtensionsCubit>(
      () => _i578.ExtensionsCubit(gh<_i346.ExtensionsRepository>()),
    );
    gh.lazySingleton<_i614.TriggersCubit>(
      () => _i614.TriggersCubit(gh<_i612.TriggersRepository>()),
    );
    gh.lazySingleton<_i211.ApprovalsBloc>(
      () => _i211.ApprovalsBloc(
        gh<_i955.ApprovalsRepository>(),
        gh<_i39.AppEventBus>(),
      ),
    );
    gh.lazySingleton<_i210.ConnectionCubit>(
      () => _i210.ConnectionCubit(
        gh<_i162.ConnectionRepository>(),
        gh<_i39.AppEventBus>(),
      ),
    );
    gh.lazySingleton<_i341.RunsBloc>(
      () => _i341.RunsBloc(gh<_i216.RunsRepository>(), gh<_i39.AppEventBus>()),
    );
    gh.lazySingleton<_i437.ChatBloc>(
      () => _i437.ChatBloc(gh<_i1062.ChatRepository>(), gh<_i39.AppEventBus>()),
    );
    return this;
  }
}

class _$AppClientModule extends _i290.AppClientModule {}
