import SwiftUI
import MapKit

/// A utility view that finds the underlying MKMapView and injects custom gesture logic.
/// This allows us to use 1-finger for drawing/moving points while keeping the native 2-finger panning.
struct MapGestureConfigurator: UIViewRepresentable {
    var isEnabled: Bool
    var onDraw: (CGPoint, UIGestureRecognizer.State) -> Void
    
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        
        DispatchQueue.main.async {
            attachIfNeeded(from: view, coordinator: context.coordinator)
        }
        
        return view
    }
    
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        
        if let mapView = context.coordinator.mapView {
            updateGestures(mapView: mapView, coordinator: context.coordinator, isEnabled: isEnabled)
        } else {
            DispatchQueue.main.async {
                attachIfNeeded(from: uiView, coordinator: context.coordinator)
            }
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        guard let mapView = coordinator.mapView else { return }
        if let drawPan = coordinator.drawPan {
            mapView.removeGestureRecognizer(drawPan)
        }
        if let tap = coordinator.tap {
            mapView.removeGestureRecognizer(tap)
        }
        for (recognizer, originalMinTouches) in coordinator.originalMinimumTouches {
            recognizer.minimumNumberOfTouches = originalMinTouches
        }
        coordinator.originalMinimumTouches.removeAll()
        coordinator.drawPan = nil
        coordinator.tap = nil
        coordinator.mapView = nil
    }

    private func attachIfNeeded(from view: UIView, coordinator: Coordinator) {
        if coordinator.mapView == nil {
            guard let mapView = findMKMapView(from: view) else { return }
            coordinator.mapView = mapView

            let drawPan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
            drawPan.maximumNumberOfTouches = 1
            drawPan.delegate = coordinator
            mapView.addGestureRecognizer(drawPan)
            coordinator.drawPan = drawPan
            
            let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap(_:)))
            tap.numberOfTouchesRequired = 1
            tap.delegate = coordinator
            mapView.addGestureRecognizer(tap)
            coordinator.tap = tap
        }
        if let mapView = coordinator.mapView {
            updateGestures(mapView: mapView, coordinator: coordinator, isEnabled: coordinator.parent.isEnabled)
        }
    }
    
    private func updateGestures(mapView: MKMapView, coordinator: Coordinator, isEnabled: Bool) {
        for gesture in mapView.gestureRecognizers ?? [] {
            if let pan = gesture as? UIPanGestureRecognizer, pan !== coordinator.drawPan {
                if coordinator.originalMinimumTouches[pan] == nil {
                    coordinator.originalMinimumTouches[pan] = pan.minimumNumberOfTouches
                }
                let original = coordinator.originalMinimumTouches[pan] ?? 1
                pan.minimumNumberOfTouches = isEnabled ? max(2, original) : original
            }
        }
        
        coordinator.drawPan?.isEnabled = isEnabled
        coordinator.tap?.isEnabled = isEnabled
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: MapGestureConfigurator
        weak var mapView: MKMapView?
        weak var drawPan: UIPanGestureRecognizer?
        weak var tap: UITapGestureRecognizer?
        var originalMinimumTouches: [UIPanGestureRecognizer: Int] = [:]
        
        init(_ parent: MapGestureConfigurator) {
            self.parent = parent
        }
        
        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            parent.onDraw(gesture.location(in: view), gesture.state)
        }
        
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            parent.onDraw(gesture.location(in: view), .began)
            parent.onDraw(gesture.location(in: view), .ended)
        }
        
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return false
        }
        
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer == drawPan || gestureRecognizer == tap {
                return true
            }
            return false
        }
    }
    
    /// Searches upward within the local SwiftUI container/sheet hierarchy without crossing into UIWindow to avoid hijacking a background view's MKMapView.
    private func findMKMapView(from view: UIView) -> MKMapView? {
        var current: UIView? = view.superview
        var depth = 0
        while let currentView = current, !(currentView is UIWindow), depth < 8 {
            if let map = searchForMap(in: currentView) {
                return map
            }
            current = currentView.superview
            depth += 1
        }
        return nil
    }
    
    private func searchForMap(in view: UIView) -> MKMapView? {
        if let map = view as? MKMapView { return map }
        for subview in view.subviews.reversed() {
            if let map = searchForMap(in: subview) { return map }
        }
        return nil
    }
}
