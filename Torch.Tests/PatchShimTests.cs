using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using Torch.Managers.PatchManager;
using Xunit;

namespace Torch.Tests
{
    public class PatchShimTests
    {
        public static IEnumerable<object[]> Shims() => TestGame.Types()
            .Where(t => t.IsDefined(typeof(PatchShimAttribute), false))
            .Select(t => new object[] { TestGame.Key(t) });

        [Theory]
        [MemberData(nameof(Shims))]
        public void CommitsAndReverts(string shim)
        {
            Type type = TestGame.ResolveType(shim);
            MethodInfo patch = type.GetMethod("Patch", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic,
                null, new[] { typeof(PatchContext) }, null);
            Assert.True(patch != null && patch.ReturnType == typeof(void), $"{type.FullName} has no static void Patch(PatchContext)");

            var context = (PatchContext)Activator.CreateInstance(typeof(PatchContext), true);
            var committed = new List<DecoratedMethod>();
            try
            {
                patch.Invoke(null, new object[] { context });
                foreach (MethodBase method in context.PatchedMethods.ToList())
                {
                    var decorated = (DecoratedMethod)PatchManager.GetPatternInternal(method);
                    committed.Add(decorated);
                    decorated.Commit();
                }
            }
            catch (Exception e)
            {
                Exception inner = TestGame.Unwrap(e);
                throw new Exception($"{type.FullName}: {inner.GetType().Name}: {inner.Message}", inner);
            }
            finally
            {
                context.RemoveAll();
                foreach (DecoratedMethod decorated in committed)
                    decorated.Revert();
            }
        }
    }
}
