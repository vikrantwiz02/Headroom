using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows.Input;

namespace Headroom.ViewModels;

public abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected void Raise([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    /// <summary>Tells WPF every property may have changed.</summary>
    protected void RaiseAll() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(string.Empty));
}

public sealed class Command(Action<object?> run, Func<object?, bool>? canRun = null) : ICommand
{
    public Command(Action run) : this(_ => run()) { }

    public event EventHandler? CanExecuteChanged
    {
        add => CommandManager.RequerySuggested += value;
        remove => CommandManager.RequerySuggested -= value;
    }

    public bool CanExecute(object? parameter) => canRun?.Invoke(parameter) ?? true;
    public void Execute(object? parameter) => run(parameter);
}

public static class CollectionSync
{
    /// <summary>Makes <paramref name="target"/> match <paramref name="desired"/> with the fewest changes, so the UI keeps its state.</summary>
    public static void Sync<T>(this ObservableCollection<T> target, IReadOnlyList<T> desired) where T : class
    {
        for (var i = target.Count - 1; i >= 0; i--)
            if (!desired.Contains(target[i])) target.RemoveAt(i);
        for (var i = 0; i < desired.Count; i++)
        {
            var index = target.IndexOf(desired[i]);
            if (index == i) continue;
            if (index >= 0) target.Move(index, i);
            else target.Insert(i, desired[i]);
        }
    }
}
