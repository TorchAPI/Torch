using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using Torch.API;
using Torch.Utils;

namespace Torch.Tests
{
    internal static class TestGame
    {
        private const BindingFlags All = BindingFlags.Static | BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
        private static TorchAssemblyResolver _resolver;

        public static void Init()
        {
            if (_resolver == null)
                _resolver = new TorchAssemblyResolver(FindGameBinaries());
        }

        public static IEnumerable<Assembly> Assemblies()
        {
            Init();
            yield return typeof(ITorchBase).Assembly;
            yield return typeof(TorchBase).Assembly;
            yield return Assembly.Load("Torch.Server");
        }

        public static Type[] LoadableTypes(Assembly asm)
        {
            try
            {
                return asm.GetTypes();
            }
            catch (ReflectionTypeLoadException e)
            {
                return e.Types.Where(t => t != null).ToArray();
            }
        }

        public static IEnumerable<Type> Types() => Assemblies().SelectMany(LoadableTypes);

        public static IEnumerable<FieldInfo> Fields() => Types().SelectMany(t => t.GetFields(All));

        public static string Key(Type type) => $"{type.Assembly.GetName().Name}|{type.FullName}";

        public static string Key(FieldInfo field) => $"{Key(field.DeclaringType)}|{field.Name}";

        public static Type ResolveType(string key)
        {
            Init();
            string[] parts = key.Split('|');
            return Assembly.Load(parts[0]).GetType(parts[1], true);
        }

        public static FieldInfo ResolveField(string key)
        {
            string[] parts = key.Split('|');
            return ResolveType(key).GetField(parts[2], All) ?? throw new MissingFieldException(parts[1], parts[2]);
        }

        public static Exception Unwrap(Exception e) => e is TargetInvocationException && e.InnerException != null ? Unwrap(e.InnerException) : e;

        private static string FindGameBinaries()
        {
            string env = Environment.GetEnvironmentVariable("TORCH_GAME_BINARIES");
            if (!string.IsNullOrEmpty(env))
                return env;

            string dir = Path.GetDirectoryName(typeof(TestGame).Assembly.Location);
            while (!string.IsNullOrEmpty(dir))
            {
                string gameBin = Path.Combine(dir, "GameBinaries");
                if (Directory.Exists(gameBin))
                    return gameBin;
                dir = Path.GetDirectoryName(dir);
            }
            throw new DirectoryNotFoundException("No GameBinaries folder above the test assembly; set TORCH_GAME_BINARIES.");
        }
    }
}
