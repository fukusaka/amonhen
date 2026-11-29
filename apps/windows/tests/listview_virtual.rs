//! windows-reactor の ListView の遅延の項目（`ListView::virtual_source`）。部品は作らず、reactor の記録する
//! runtime（`RecordingRuntime`）で、Pump が出す命令を確かめる。

use std::cell::RefCell;
use std::rc::Rc;

use windows_reactor::test::{
    Command, EventId, NodeId, PropertyId, Pump, RealizedContainer, RecordingRuntime,
};
use windows_reactor::*;

/// 作った行の番号を覚える、`len` 行の遅延の項目。
fn source(revision: u64, len: usize, built: &Rc<RefCell<Vec<usize>>>) -> VirtualSource {
    let built = Rc::clone(built);
    VirtualSource::new(
        revision,
        len,
        move |index| format!("row-{revision}-{index}"),
        move |index| {
            built.borrow_mut().push(index);
            TextBlock::new().text(format!("{index}"))
        },
    )
    .item_min_height(26.0)
}

fn commands(pump: &Pump<RecordingRuntime>) -> Vec<Command> {
    pump.runtime()
        .commands()
        .iter()
        .flatten()
        .cloned()
        .collect()
}

/// 仮想の一覧の部品（CreateVirtualCollection の node）と、その命令。
fn created(pump: &Pump<RecordingRuntime>) -> (NodeId, Command) {
    commands(pump)
        .into_iter()
        .find_map(|command| match command {
            Command::CreateVirtualCollection { node, .. } => Some((node, command)),
            _ => None,
        })
        .expect("a virtual collection")
}

#[test]
fn virtual_list_view_builds_no_rows_until_realized() {
    let built = Rc::new(RefCell::new(Vec::new()));
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(
        ListView::new()
            .virtual_source(source(1, 12_000, &built))
            .into(),
    )
    .unwrap();

    let (_, command) = created(&pump);
    let Command::CreateVirtualCollection {
        item_count,
        item_min_height,
        ..
    } = &command
    else {
        unreachable!()
    };
    assert_eq!(*item_count, 12_000);
    assert_eq!(*item_min_height, Some(26.0));
    assert!(format!("{command:?}").contains("ListView"));
    assert!(built.borrow().is_empty());
}

#[test]
fn virtual_list_view_realizes_only_the_requested_rows() {
    let built = Rc::new(RefCell::new(Vec::new()));
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(
        ListView::new()
            .virtual_source(source(1, 12_000, &built))
            .into(),
    )
    .unwrap();
    let (list, _) = created(&pump);

    pump.runtime_mut()
        .queue_realize(list, RealizedContainer(7), 11_999);
    let outcomes = pump.process_realizations().unwrap();

    assert_eq!(outcomes.len(), 1);
    assert_eq!(*built.borrow(), [11_999]);
    assert!(commands(&pump).iter().any(|command| matches!(
        command,
        Command::AttachRealized { collection, container: RealizedContainer(7), .. }
            if *collection == list
    )));
}

#[test]
fn virtual_list_view_keeps_its_selection_and_events() {
    let built = Rc::new(RefCell::new(Vec::new()));
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(
        ListView::new()
            .selected_index(3)
            .on_selection_changed(|_: Option<usize>| {})
            .virtual_source(source(1, 100, &built))
            .into(),
    )
    .unwrap();
    let (list, _) = created(&pump);
    let mounted = commands(&pump);
    assert!(mounted.iter().any(|command| matches!(
        command,
        Command::SetProperty { node, property: PropertyId::ListViewSelectedIndex, .. }
            if *node == list
    )));
    assert!(mounted.iter().any(|command| matches!(
        command,
        Command::SubscribeEvent { node, event: EventId::ListViewSelectionChanged, .. }
            if *node == list
    )));
}

#[test]
fn new_keys_reset_the_list_before_the_selection_is_set() {
    let built = Rc::new(RefCell::new(Vec::new()));
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(
        ListView::new()
            .selected_index(3)
            .virtual_source(source(1, 100, &built))
            .into(),
    )
    .unwrap();
    let (list, _) = created(&pump);
    pump.runtime_mut()
        .queue_realize(list, RealizedContainer(1), 3);
    pump.process_realizations().unwrap();
    let before = pump.runtime().commands().len();

    pump.update_view(
        ListView::new()
            .selected_index(5)
            .virtual_source(source(2, 200, &built))
            .into(),
    )
    .unwrap();

    let update: Vec<Command> = pump.runtime().commands()[before..]
        .iter()
        .flatten()
        .cloned()
        .collect();
    // 同じ一覧のまま（作り直さない）、項目を替えてから選ぶ行を変える。
    assert!(
        !update
            .iter()
            .any(|command| matches!(command, Command::CreateVirtualCollection { .. }))
    );
    let reset = update
        .iter()
        .position(|command| {
            matches!(
                command,
                Command::ResetVirtualCollection { node, item_count: 200, .. } if *node == list
            )
        })
        .expect("a reset");
    let selected = update
        .iter()
        .position(|command| {
            matches!(
                command,
                Command::SetProperty { node, property: PropertyId::ListViewSelectedIndex, .. }
                    if *node == list
            )
        })
        .expect("the new selection");
    assert!(reset < selected);
    // 作ってあった行は外す。
    assert!(update.iter().any(|command| matches!(
        command,
        Command::DetachRealized { collection, .. } if *collection == list
    )));
}

#[test]
fn same_keys_rebuild_only_the_realized_rows() {
    let built = Rc::new(RefCell::new(Vec::new()));
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(
        ListView::new()
            .virtual_source(source(1, 100, &built))
            .into(),
    )
    .unwrap();
    let (list, _) = created(&pump);
    pump.runtime_mut()
        .queue_realize(list, RealizedContainer(1), 40);
    pump.process_realizations().unwrap();
    let before = pump.runtime().commands().len();
    built.borrow_mut().clear();

    pump.update_view(
        ListView::new()
            .virtual_source(source(1, 100, &built))
            .into(),
    )
    .unwrap();

    assert_eq!(*built.borrow(), [40]);
    assert!(
        !pump.runtime().commands()[before..]
            .iter()
            .flatten()
            .any(|command| matches!(command, Command::ResetVirtualCollection { .. }))
    );
}

#[test]
fn a_list_view_switches_between_eager_and_virtual_items() {
    let built = Rc::new(RefCell::new(Vec::new()));
    let mut pump = Pump::new(RecordingRuntime::default());
    pump.mount_view(ListView::new().into()).unwrap();
    assert!(
        !commands(&pump)
            .iter()
            .any(|command| matches!(command, Command::CreateVirtualCollection { .. }))
    );

    pump.update_view(ListView::new().virtual_source(source(1, 10, &built)).into())
        .unwrap();
    let (list, _) = created(&pump);

    let before = pump.runtime().commands().len();
    pump.update_view(ListView::new().into()).unwrap();
    let update: Vec<Command> = pump.runtime().commands()[before..]
        .iter()
        .flatten()
        .cloned()
        .collect();
    assert!(update.iter().any(|command| matches!(
        command,
        Command::Create { node, .. } if *node != list
    )));
}
