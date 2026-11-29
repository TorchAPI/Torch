using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using Xunit;

namespace Torch.Tests
{
    public class AssemblyLoadTests
    {
        public static IEnumerable<object[]> Assemblies() => TestGame.Assemblies().Select(a => new object[] { a.GetName().Name });

        [Theory]
        [MemberData(nameof(Assemblies))]
        public void AllTypesLoad(string assembly)
        {
            TestGame.Init();
            try
            {
                Assembly.Load(assembly).GetTypes();
            }
            catch (ReflectionTypeLoadException e)
            {
                string errors = string.Join("\n", e.LoaderExceptions.Select(x => x.Message).Distinct().Take(20));
                Assert.True(false, $"{assembly} has types that fail to load against this game build:\n{errors}");
            }
        }
    }
}
