import SwiftUI

struct TaskProjectMoveMenuItems: View {
    let options: TaskProjectMove.Options
    let onMove: (Project?) -> Void
    var onMakeProject: (() -> Void)? = nil

    private var makesProject: (() -> Void)? { options.canMakeProject ? onMakeProject : nil }

    var body: some View {
        if !options.destinations.isEmpty || makesProject != nil {
            Menu(TaskProjectMove.moveTitle) {
                ForEach(options.destinations) { project in
                    Button(project.name) { onMove(project) }
                }
                if let makesProject {
                    if !options.destinations.isEmpty { Divider() }
                    Button(TaskProjectMove.newProjectTitle, action: makesProject)
                }
            }
        }
        if options.removableFrom != nil {
            Button(TaskProjectMove.chatsTitle) { onMove(nil) }
        }
    }
}
